# Windows implementation of the AbstractFilesystem interface.
#
# Win32 has no `*at()` family of calls, but `NtCreateFile` accepts a directory handle as `RootDirectory` and
# resolves a name relative to it, as posix `openat` does. Every open here goes through it for that reason.
# xref: https://learn.microsoft.com/en-us/windows/win32/api/winternl/nf-winternl-ntcreatefile

using Base.Libc: WindowsRawSocket

# Win32 constants

const GENERIC_READ    = 0x80000000
const GENERIC_WRITE   = 0x40000000
const GENERIC_EXECUTE = 0x20000000

const FILE_SHARE_READ   = 0x00000001
const FILE_SHARE_WRITE  = 0x00000002
const FILE_SHARE_DELETE = 0x00000004
const FILE_SHARE = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE

# NT create options & dispositions (`NtCreateFile`); the dispositions are numbered differently to Win32's
const FILE_DIRECTORY_FILE           = 0x00000001
const FILE_SYNCHRONOUS_IO_NONALERT  = 0x00000020
const FILE_NON_DIRECTORY_FILE       = 0x00000040
const FILE_OPEN_FOR_BACKUP_INTENT   = 0x00004000 # required to open a directory
const FILE_OPEN_REPARSE_POINT       = 0x00200000 # do not follow a final symbolic link, as posix `O_NOFOLLOW`
const FILE_OPEN                     = 0x00000001
const FILE_CREATE                   = 0x00000002
const FILE_OPEN_IF                  = 0x00000003
const FILE_OVERWRITE                = 0x00000004
const FILE_OVERWRITE_IF             = 0x00000005

# Access rights
const FILE_LIST_DIRECTORY  = 0x00000001
const FILE_READ_ATTRIBUTES = 0x00000080
const SYNCHRONIZE          = 0x00100000

const STATUS_DELETE_PENDING = reinterpret(Cint, 0xC0000055)
const STATUS_END_OF_FILE = reinterpret(Cint, 0xC0000011)
const STATUS_PIPE_BROKEN = reinterpret(Cint, 0xC000014B)
const STATUS_NO_MORE_FILES = reinterpret(Cint, 0x80000006) # verified empirically

const FILE_ATTRIBUTE_READONLY      = 0x00000001
const FILE_ATTRIBUTE_DIRECTORY     = 0x00000010
const FILE_ATTRIBUTE_REPARSE_POINT = 0x00000400

const FILETIME_EPOCH_OFFSET = 116444736000000000 # 100ns intervals from 1601-01-01 to 1970-01-01

const CRT_O_APPEND = 0x0008
const CRT_O_BINARY = 0x8000

# NT layer
#
# `NtCreateFile` differs from `CreateFileW` in ways that the code below depends on, each verified against the platform:
# 1. No access is granted implicitly: zero access is rejected, metadata queries need `FILE_READ_ATTRIBUTES`,
#    and `SYNCHRONIZE` must be asked for.
# 2. `FILE_SYNCHRONOUS_IO_NONALERT` requires `SYNCHRONIZE`, failing with `STATUS_INVALID_PARAMETER` without it
#    (`GENERIC_READ` does not imply it).
# 3. Without `FILE_SYNCHRONOUS_IO_NONALERT` a handle is asynchronous, and CRT IO through it silently misbehaves
#    (reads return no data, close fails). A handle that backs an `IOStream` must be opened with it, and an
#    attribute-only handle must not be, and is kept strictly non-IO.
# 4. Case handling is left to the filesystem: `OBJ_CASE_INSENSITIVE` only affects the device namespace part of a path.
# 5. The documentation directs callers not to request `FILE_READ_DATA`/`FILE_WRITE_DATA`/`FILE_EXECUTE` on
#    directories, which the `GENERIC_*` rights of the access checks below expand to. NTFS accepts this, other
#    filesystems may not.

struct UNICODE_STRING
    Length::UInt16
    MaximumLength::UInt16
    Buffer::Ptr{UInt16}
end

struct OBJECT_ATTRIBUTES
    Length::Culong
    RootDirectory::Ptr{Cvoid}
    ObjectName::Ptr{UNICODE_STRING}
    Attributes::Culong
    SecurityDescriptor::Ptr{Cvoid}
    SecurityQualityOfService::Ptr{Cvoid}
end

struct IO_STATUS_BLOCK
    Status::Cint
    _pad::UInt32
    Information::Csize_t
end

ntsuccess(status::Cint) = status >= 0

doserror(status::Cint) = @ccall "ntdll".RtlNtStatusToDosError(status::Cint)::UInt32

# The `errno` that each Win32 error code amounts to: the rest of the package tells failures apart by `errno`
const ERRNOS = Dict{UInt32, Int32}(
    2 => Libc.ENOENT,      # ERROR_FILE_NOT_FOUND
    3 => Libc.ENOENT,      # ERROR_PATH_NOT_FOUND
    5 => Libc.EACCES,      # ERROR_ACCESS_DENIED
    6 => Libc.EBADF,       # ERROR_INVALID_HANDLE
    17 => Libc.EXDEV,      # ERROR_NOT_SAME_DEVICE
    19 => Libc.EROFS,      # ERROR_WRITE_PROTECT
    32 => Libc.EBUSY,      # ERROR_SHARING_VIOLATION
    80 => Libc.EEXIST,     # ERROR_FILE_EXISTS
    87 => Libc.EINVAL,     # ERROR_INVALID_PARAMETER
    123 => Libc.ENOENT,    # ERROR_INVALID_NAME
    145 => Libc.ENOTEMPTY, # ERROR_DIR_NOT_EMPTY
    183 => Libc.EEXIST,    # ERROR_ALREADY_EXISTS
    267 => Libc.ENOTDIR,   # ERROR_DIRECTORY
    1314 => Libc.EPERM,    # ERROR_PRIVILEGE_NOT_HELD
    4390 => Libc.EINVAL,   # ERROR_NOT_A_REPARSE_POINT
)

failed(operation::String, code::Integer = Libc.GetLastError()) = throw(failure(operation, "", get(ERRNOS, code, Libc.EIO)))

"""
    ntpath(path::AbstractString) -> String

Convert a Win32-style path (`C:\\…`, `\\\\server\\share`) into the NT namespace
(`\\??\\C:\\…`, `\\??\\UNC\\server\\share`) required by `NtCreateFile`.
"""
function ntpath(path::AbstractString)
    startswith(path, "\\\\?\\") && return "\\??\\" * path[5:end] # long-path prefix
    startswith(path, "\\\\") && return "\\??\\UNC\\" * path[3:end]
    startswith(path, '\\') && return "\\??\\" * first(String(cwd()), 2) * path # rooted on the current drive
    endswith(path, ':') && return "\\??\\" * path * '\\' # a drive's root directory: without the separator it is the volume
    "\\??\\" * path
end

"""
    ntcreate(root, wname, desired, disposition, options) -> (status, WindowsRawSocket)

Open a file via `NtCreateFile`, giving its status and, where that is a success,
the handle opened. `wname` is a WTF-16 path resolved against the directory
handle `root` (the Windows analogue of `openat`) or, when `root` is `C_NULL`,
an absolute `\\??\\`-prefixed path.
"""
function ntcreate(root::Union{Ptr{Cvoid}, LocalFileHandle}, wname::Vector{UInt16}, desired::UInt32,
                  disposition::UInt32, options::UInt32)
    length(wname) <= 32767 || throw(ArgumentError("NT object names are limited to 32767 characters"))
    len = UInt16(2 * length(wname))
    us = Ref(UNICODE_STRING(len, len, pointer(wname)))
    attr = Ref(OBJECT_ATTRIBUTES(sizeof(OBJECT_ATTRIBUTES), rootpointer(root),
                                 Base.unsafe_convert(Ptr{UNICODE_STRING}, us),
                                 0, C_NULL, C_NULL))
    iosb = Ref(IO_STATUS_BLOCK(0, 0, 0))
    result = Ref{WindowsRawSocket}()
    status = GC.@preserve root us wname begin
        status, retries = Cint(0), 0
        while true
            status = @ccall "ntdll".NtCreateFile(
                result::Ptr{WindowsRawSocket},
                desired::UInt32,
                attr::Ptr{OBJECT_ATTRIBUTES},
                iosb::Ptr{IO_STATUS_BLOCK},
                C_NULL::Ptr{Cvoid}, # AllocationSize
                0::UInt32,          # FileAttributes
                FILE_SHARE::UInt32,
                disposition::UInt32,
                options::UInt32,
                C_NULL::Ptr{Cvoid}, # EaBuffer
                0::UInt32)::Cint    # EaLength
            ntsuccess(status) && break
            # A file pending deletion may become openable once the deleting handle closes
            (status == STATUS_DELETE_PENDING && retries < 100) || break
            retries += 1
            sleep(0.01)
        end
        status
    end
    status, result[]
end

# The root as it is within what a call is given, where `root` is to be kept from being collected until the call returns
rootpointer(root::Ptr{Cvoid}) = root
rootpointer(root::LocalFileHandle) = (checkopen(root); reinterpret(Ptr{Cvoid}, root.fd))

# The handle that `ntcreate` opens, or the error that its failure is
function ntopen(root::Union{Ptr{Cvoid}, LocalFileHandle}, wname::Vector{UInt16}, desired::UInt32,
                disposition::UInt32, options::UInt32)
    status, fd = ntcreate(root, wname, desired, disposition, options)
    ntsuccess(status) || failed("NtCreateFile", doserror(status))
    fd
end

# Handles

# The access and options that a handle for `desired` is opened with, to what a link leads to if `follow` and else to the link
function opening(desired::UInt32, follow::Bool)
    options = FILE_OPEN_FOR_BACKUP_INTENT | if follow 0x00000000 else FILE_OPEN_REPARSE_POINT end
    if iszero(desired) # attribute-only, for metadata queries and relative opens: the analogue of posix `O_PATH`
        SYNCHRONIZE | FILE_READ_ATTRIBUTES, options
    else # synchronous, so that it can back CRT IO
        SYNCHRONIZE | desired, options | FILE_SYNCHRONOUS_IO_NONALERT
    end
end

function openat(root::Union{Ptr{Cvoid}, LocalFileHandle}, wname::Vector{UInt16}, desired::UInt32, follow::Bool)
    access, options = opening(desired, follow)
    finalizer(close, LocalFileHandle(ntopen(root, wname, access, FILE_OPEN, options), access, true))
end

# Resolving from the filesystem walks the full NT path from the root, so is open to path-component races

# The root handle and WTF-16 name that `NtCreateFile` resolves
target(::LocalFilesystem, path::WindowsPath) = C_NULL, transcode(UInt16, ntpath(String(path)))
# NT names have neither `.`, where the empty name is the directory itself, nor `..`, which is gone up by the path of the handle
function target(hdl::LocalFileHandle, path::WindowsPath)
    checkopen(hdl)
    iszero(first(leadingparents(genericpath(path)))) || return target(LocalFilesystem(), WindowsPath(fullpath(hdl, path)))
    hdl, transcode(UInt16, if String(path) == pseudoself(WindowsPath) "" else String(path) end)
end

access(read::Bool, write::Bool) = GENERIC_READ * read | GENERIC_WRITE * write

"""
    handle(base, path::WindowsPath; read::Bool = false, write::Bool = false, follow::Bool = true)

Open a `LocalFileHandle` with the requested access (defaulting to none, the
analogue of posix `O_PATH`), to what a symbolic link or junction leads to. With
`follow = false` it is to the link itself, which can be neither read nor
written: that is `ELOOP`, as on posix.
"""
function handle(base::LocalFileBase, path::WindowsPath; read::Bool = false, write::Bool = false, follow::Bool = true)
    readable = if follow || !(read || write) 0x00000000 else FILE_READ_ATTRIBUTES end # to see whether it is a link
    hdl = openat(target(base, path)..., access(read, write) | readable, follow)
    (iszero(readable) || !islink(hdl)) && return hdl
    close(hdl)
    throw(failure("open", path, Libc.ELOOP))
end

function Base.close(hdl::LocalFileHandle)
    hdl.open || return
    hdl.open = false
    closefd(hdl.fd)
end

closefd(fd::WindowsRawSocket) = (iszero(@ccall "kernel32".CloseHandle(fd::WindowsRawSocket)::Cint) && failed("CloseHandle"); nothing)

function finalpath(hdl::LocalFileHandle)
    buf = Vector{UInt16}(undef, 8192) # caps the length of the path; grow it should long paths need supporting
    n = @ccall "kernel32".GetFinalPathNameByHandleW(hdl::WindowsRawSocket,
                                                     buf::Ptr{UInt16}, length(buf)::UInt32,
                                                     UInt32(0)::UInt32)::UInt32 # 0 = VOLUME_NAME_DOS
    iszero(n) && failed("GetFinalPathNameByHandleW")
    n > length(buf) && error("Path too long for the name buffer")
    path = transcode(String, view(buf, 1:n))
    startswith(path, "\\\\?\\UNC\\") && return "\\\\" * path[9:end]
    startswith(path, "\\\\?") && return path[5:end]
    path
end

lastpath(hdl::LocalFileHandle) = LocalFilepath(WindowsPath(finalpath(hdl)))

function cwd()
    buf = Vector{UInt16}(undef, 261)
    while true
        n = @ccall "kernel32".GetCurrentDirectoryW(length(buf)::UInt32, buf::Ptr{UInt16})::UInt32
        iszero(n) && failed("GetCurrentDirectoryW")
        n < length(buf) && return parse(LocalFilepath, transcode(String, view(buf, 1:n)))
        resize!(buf, n) # too small: `n` is then the length needed
    end
end

# Through Base, because libuv also records the working directory of each drive when it changes directory
Base.cd(dir::LocalFileHandle) = cd(finalpath(dir))

Base.show(io::IO, hdl::LocalFileHandle) =
    print(io, "LocalFileHandle(", if isopen(hdl) finalpath(hdl) else "closed" end, ')')

reopen(hdl::LocalFileHandle, opts::NamedTuple) = reopen(hdl, desiredaccess(opts), if opts.truncate FILE_OVERWRITE else FILE_OPEN end)

function reopen(hdl::LocalFileHandle, desired::UInt32, disposition::UInt32 = FILE_OPEN)
    checkopen(hdl)
    hdl.flags == desired && disposition == FILE_OPEN && return hdl
    fd = ntopen(C_NULL, transcode(UInt16, ntpath(finalpath(hdl))), desired | SYNCHRONIZE, disposition,
                FILE_OPEN_FOR_BACKUP_INTENT | FILE_SYNCHRONOUS_IO_NONALERT)
    LocalFileHandle(fd, desired, true)
end

# Stat

const BY_HANDLE_FILE_INFORMATION = NTuple{13, UInt32} # sizeof == 52

filetime(lo::UInt32, hi::UInt32) =
    (Int64(UInt64(hi) << 32 | UInt64(lo)) - FILETIME_EPOCH_OFFSET) / 1e7

function fileinformation(hdl::LocalFileHandle)
    info = Ref{BY_HANDLE_FILE_INFORMATION}()
    ok = @ccall "kernel32".GetFileInformationByHandle(hdl::WindowsRawSocket,
                                                      info::Ptr{BY_HANDLE_FILE_INFORMATION})::Cint
    iszero(ok) && failed("GetFileInformationByHandle")
    info[]
end

function statinterpret(info::BY_HANDLE_FILE_INFORMATION)
    attrs, size = info[1], UInt64(info[9]) << 32 | UInt64(info[10])
    perms = if iszero(attrs & FILE_ATTRIBUTE_READONLY) 0o777 else 0o555 end
    mode = if !iszero(attrs & FILE_ATTRIBUTE_REPARSE_POINT)
        S_IFLNK | 0o777
    elseif iszero(attrs & FILE_ATTRIBUTE_DIRECTORY)
        S_IFREG | (perms & 0o666)
    else
        S_IFDIR | perms
    end
    PosixStat(
        info[8],                              # dev: volume serial number
        UInt(info[12]) << 32 | UInt(info[13]), # ino: file index
        mode,
        info[11],                             # nlink
        0,                                    # uid
        0,                                    # gid
        0,                                    # rdev
        size,
        4096,                                 # blksize
        cld(size, 512),                       # blocks
        filetime(info[6], info[7]),           # mtime
        filetime(info[2], info[3]))           # ctime
end

Base.stat(hdl::LocalFileHandle) = statinterpret(fileinformation(hdl))

# Handles are opened on the reparse point itself, so `stat` is already `lstat`
Base.islink(hdl::LocalFileHandle) = !iszero(fileinformation(hdl)[1] & FILE_ATTRIBUTE_REPARSE_POINT)

# Opening IO streams

# A duplicate refers to the same file object as its source, and so shares its file position, like a posix `dup`
function duphandle(hdl::LocalFileHandle)
    proc = @ccall "kernel32".GetCurrentProcess()::Ptr{Cvoid}
    dup = Ref{WindowsRawSocket}()
    ok = @ccall "kernel32".DuplicateHandle(proc::Ptr{Cvoid}, hdl::WindowsRawSocket,
                                          proc::Ptr{Cvoid}, dup::Ptr{WindowsRawSocket},
                                          0::UInt32, 0::Cint, 0x2::UInt32)::Cint # DUPLICATE_SAME_ACCESS
    iszero(ok) && failed("DuplicateHandle")
    @ccall "kernel32".SetFilePointerEx(dup[]::WindowsRawSocket, 0::Int64, C_NULL::Ptr{Int64}, 0::UInt32)::Cint # which a pipe refuses
    dup[]
end

# Takes ownership of `fd`: `_open_osfhandle` transfers the OS handle to the CRT fd, which the stream owns
function stream(fd::WindowsRawSocket, append::Bool, lock::Bool)
    crtfd = ccall(:_open_osfhandle, Cint, (WindowsRawSocket, Cint), fd, CRT_O_BINARY | CRT_O_APPEND * append)
    if crtfd == -1
        closefd(fd)
        throw(SystemError("_open_osfhandle"))
    end
    io = fdio("<LocalFilesystem>", crtfd, true) # without a name, `fdio` formats one from the descriptor
    io._dolock = lock
    io
end

desiredaccess(opts) =
    GENERIC_READ * opts.read | GENERIC_WRITE * (opts.write || opts.append || opts.create || opts.truncate) | SYNCHRONIZE

createdisposition(opts) = if opts.create
    if opts.truncate FILE_OVERWRITE_IF else FILE_OPEN_IF end
elseif opts.truncate
    FILE_OVERWRITE
else
    FILE_OPEN
end

function Base.open(hdl::LocalFileHandle; lock::Bool = true, kwargs...)
    opts = openoptions(; kwargs...)
    stream(if hdl.flags == desiredaccess(opts) && !opts.truncate duphandle(hdl) else reopen(hdl, opts).fd end, opts.append, lock)
end

function Base.open(base::LocalFileBase, path::WindowsPath; lock::Bool = true, exclusive::Bool = false, kwargs...)
    opts = openoptions(; kwargs...)
    stream(openfd(base, path, opts, if exclusive FILE_CREATE else createdisposition(opts) end), opts.append, lock)
end

# Reading and writing

const READING, REPLACING = openoptions(read = true), openoptions(write = true, create = true, truncate = true)

openfd(base::LocalFileBase, path::WindowsPath, opts::NamedTuple, disposition::UInt32 = createdisposition(opts)) =
    ntopen(target(base, path)..., desiredaccess(opts), disposition, FILE_OPEN_FOR_BACKUP_INTENT | FILE_SYNCHRONOUS_IO_NONALERT)

isreading(hdl::LocalFileHandle) = !iszero(hdl.flags & GENERIC_READ)
iswriting(hdl::LocalFileHandle) = !iszero(hdl.flags & GENERIC_WRITE)

iofd(io::IOStream) = Libc._get_osfhandle(fd(io))

function fdsize(fd)
    size = Ref{Int64}(0)
    @ccall "kernel32".GetFileSizeEx(fd::WindowsRawSocket, size::Ptr{Int64})::Cint # which fails for what has no size
    size[]
end

# The NT calls give their status, and need no look at an error that something else might have replaced since. A position is
# ignored by what has none, such as a pipe.

function readsome(fd, dest::Ptr{UInt8}, count::Integer, position::Int)
    iosb = Ref(IO_STATUS_BLOCK(0, 0, 0))
    status = @ccall gc_safe = true "ntdll".NtReadFile(
        fd::WindowsRawSocket,
        C_NULL::Ptr{Cvoid}, # Event
        C_NULL::Ptr{Cvoid}, # ApcRoutine
        C_NULL::Ptr{Cvoid}, # ApcContext
        iosb::Ptr{IO_STATUS_BLOCK},
        dest::Ptr{UInt8},
        min(count, MAX_TRANSFER)::UInt32,
        Ref(Int64(position))::Ptr{Int64},
        C_NULL::Ptr{UInt32})::Cint # Key
    status in (STATUS_END_OF_FILE, STATUS_PIPE_BROKEN) && return 0, position
    transferred("NtReadFile", status, iosb[], position)
end

function writesome(fd, from::Ptr{UInt8}, count::Integer, position::Int)
    iosb = Ref(IO_STATUS_BLOCK(0, 0, 0))
    status = @ccall gc_safe = true "ntdll".NtWriteFile(
        fd::WindowsRawSocket,
        C_NULL::Ptr{Cvoid}, # Event
        C_NULL::Ptr{Cvoid}, # ApcRoutine
        C_NULL::Ptr{Cvoid}, # ApcContext
        iosb::Ptr{IO_STATUS_BLOCK},
        from::Ptr{UInt8},
        min(count, MAX_TRANSFER)::UInt32,
        Ref(Int64(position))::Ptr{Int64},
        C_NULL::Ptr{UInt32})::Cint # Key
    transferred("NtWriteFile", status, iosb[], position)
end

function transferred(operation::String, status::Cint, iosb::IO_STATUS_BLOCK, position::Int)
    ntsuccess(status) || failed(operation, doserror(status))
    Int(iosb.Information), position + Int(iosb.Information)
end

# Directory iterator

# Field offsets of the `FILE_BOTH_DIR_INFORMATION` records returned by `NtQueryDirectoryFile` (x86-64 layout)
const FBDI_NEXTENTRY_OFFSET = 0
const FBDI_ATTRS_OFFSET     = 56
const FBDI_NAMELEN_OFFSET   = 60
const FBDI_NAME_OFFSET      = 94

const DIRECTORY_ACCESS = FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | SYNCHRONIZE
# Without `FILE_OPEN_REPARSE_POINT`: a directory open follows junctions and directory symlinks, as posix `opendir` does
const DIRECTORY_OPTIONS = FILE_DIRECTORY_FILE | FILE_OPEN_FOR_BACKUP_INTENT | FILE_SYNCHRONOUS_IO_NONALERT

const DIRENT_BUFFER_BYTES = 32768

"""
    DirReader

Iterator over the entries of the directory pinned by its handle. The
directory is opened once, and every entry is resolved relative to that
handle, so no path component above it can be raced away. Exhausting the
iterator does not close it: the handle stays open (until explicit `close` or
garbage collection) so that entries remain resolvable, and re-iterating a
live reader rewinds it.
"""
mutable struct DirReader
    const dir::LocalFileHandle
    const buf::Vector{UInt8}
    pos::Int
    len::Int
    restart::Bool
end

# It is `dir` that is finalized, as the entries hold it when they have outlived the reader
DirReader(fd::WindowsRawSocket) =
    DirReader(finalizer(close, LocalFileHandle(fd, DIRECTORY_ACCESS, true)), Vector{UInt8}(undef, DIRENT_BUFFER_BYTES), 0, 0, true)

Base.isopen(reader::DirReader) = isopen(reader.dir)
Base.IteratorSize(::Type{DirReader}) = Base.SizeUnknown()
Base.eltype(::Type{DirReader}) = Pair{String, UInt16}

Base.show(io::IO, reader::DirReader) =
    print(io, "DirReader(", reader.dir, if isopen(reader) "" else ", closed" end, ")")

Base.close(reader::DirReader) = close(reader.dir)

donewith(reader::DirReader) = close(reader)

# An empty name relative to a handle reopens the pinned directory itself (verified; rejected for file objects)
function children(base::LocalFileBase, path::WindowsPath)
    reader = DirReader(ntopen(target(base, path)..., DIRECTORY_ACCESS, FILE_OPEN, DIRECTORY_OPTIONS))
    reader.dir => reader
end

function Base.iterate(reader::DirReader)
    isopen(reader) || throw(ArgumentError("Directory reader is closed; call `children` again to re-read the directory"))
    reader.pos, reader.len, reader.restart = 0, 0, true
    iterate(reader, nothing)
end

function Base.iterate(reader::DirReader, ::Nothing)
    isopen(reader) || return
    buf = reader.buf
    while true
        if reader.pos >= reader.len
            iosb = Ref(IO_STATUS_BLOCK(0, 0, 0))
            restart = UInt8(reader.restart)
            status = @ccall "ntdll".NtQueryDirectoryFile(
                reader.dir::WindowsRawSocket,
                C_NULL::Ptr{Cvoid},            # Event
                C_NULL::Ptr{Cvoid},            # ApcRoutine
                C_NULL::Ptr{Cvoid},            # ApcContext
                iosb::Ptr{IO_STATUS_BLOCK},
                buf::Ptr{UInt8},
                sizeof(buf)::UInt32,
                Cint(3)::Cint,                 # FileBothDirectoryInformation
                UInt8(0)::Cuchar,              # ReturnSingleEntry = FALSE
                C_NULL::Ptr{Cvoid},            # FileName (template)
                restart::Cuchar)::Cint         # RestartScan, on the first call only
            reader.restart = false
            n = Int(iosb[].Information)
            if iszero(n) # the end of the listing; the handle stays open so that entries remain resolvable
                (status == STATUS_NO_MORE_FILES || ntsuccess(status)) && return
                failed("NtQueryDirectoryFile", doserror(status))
            end
            # A warning status (such as STATUS_NO_MORE_FILES) may still deliver a final batch of records
            reinterpret(UInt32, status) >= 0xC0000000 &&
                failed("NtQueryDirectoryFile", doserror(status))
            reader.pos, reader.len = 0, n
        end
        record = reader.pos
        field(offset) = reinterpret(UInt32, view(buf, record + offset + 1:record + offset + 4))[1]
        next = field(FBDI_NEXTENTRY_OFFSET)
        reader.pos = if iszero(next) reader.len else record + Int(next) end
        namelen = field(FBDI_NAMELEN_OFFSET) ÷ sizeof(UInt16)
        name = transcode(String, collect(reinterpret(UInt16, view(buf, record + FBDI_NAME_OFFSET + 1:record + FBDI_NAME_OFFSET + 2 * namelen))))
        (name == "." || name == "..") && continue
        return name => kind(field(FBDI_ATTRS_OFFSET)), nothing
    end
end

# What the attributes of an entry say it is, as the type bits of a mode: a link before a directory, as a link to one is both
function kind(attrs::UInt32)
    iszero(attrs & FILE_ATTRIBUTE_REPARSE_POINT) || return S_IFLNK
    if iszero(attrs & FILE_ATTRIBUTE_DIRECTORY) S_IFREG else S_IFDIR end
end

# The `stat` of what `wname` leads to from `root`, through a final link if `follow`, or of nothing where it leads nowhere
function statat(root::Union{Ptr{Cvoid}, LocalFileHandle}, wname::Vector{UInt16}, follow::Bool)
    access, options = opening(0x00000000, follow)
    status, fd = ntcreate(root, wname, access, FILE_OPEN, options)
    if !ntsuccess(status)
        errno = get(ERRNOS, doserror(status), Libc.EIO)
        errno in (Libc.ENOENT, Libc.ENOTDIR) || throw(failure("stat", "", errno))
        return absent()
    end
    hdl = LocalFileHandle(fd, access, true)
    try
        stat(hdl)
    finally
        close(hdl)
    end
end

Base.stat(base::LocalFileBase, path::WindowsPath) = statat(target(base, path)..., true)
Base.lstat(base::LocalFileBase, path::WindowsPath) = statat(target(base, path)..., false)

# Extra methods: filesystem details
#
# Each asks whether the file's permissions let the current user do this (Base's meaning for paths), never what
# a given handle was opened for. The probe is a throwaway open, as Base's `isreadable` does on Windows. A handle
# has to be probed through its resolved name, as `NtCreateFile` rejects an empty relative name for file objects
# (verified), so for handles the answer is name-based and advisory.

function canopen(root::Union{Ptr{Cvoid}, LocalFileHandle}, wname::Vector{UInt16}, desired::UInt32)
    access, options = opening(desired, true)
    status, fd = ntcreate(root, wname, access, FILE_OPEN, options)
    ntsuccess(status) && close(LocalFileHandle(fd, access, true))
    ntsuccess(status)
end

for (f, desired) in ((:isreadable, GENERIC_READ), (:iswritable, GENERIC_WRITE), (:isexecutable, GENERIC_EXECUTE))
    @eval Base.$f(base::LocalFileBase, path::WindowsPath) = canopen(target(base, path)..., $desired)
    @eval Base.$f(hdl::LocalFileHandle) = $f(LocalFilesystem(), WindowsPath(finalpath(hdl)))
end

# Mutation

const DELETE = 0x00010000
const FILE_WRITE_ATTRIBUTES = 0x00000100
const FILE_ATTRIBUTE_NORMAL = 0x00000080

# Members of `FILE_INFORMATION_CLASS`
const FILE_BASIC_INFORMATION, FILE_RENAME_INFORMATION, FILE_LINK_INFORMATION, FILE_DISPOSITION_INFORMATION = 4, 10, 11, 13

# Open what `path` names from `base`, itself and not what a link there leads to, for `f` to use
function opened(f::F, base::LocalFileBase, path::WindowsPath, desired::UInt32, disposition::UInt32 = FILE_OPEN, options::UInt32 = UInt32(0)) where {F}
    fd = ntopen(target(base, path)..., desired | SYNCHRONIZE, disposition,
                options | FILE_OPEN_FOR_BACKUP_INTENT | FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT)
    closing(f, fd)
end

function setinformation(fd, class::Integer, info::Vector{UInt8})
    iosb = Ref(IO_STATUS_BLOCK(0, 0, 0))
    status = @ccall "ntdll".NtSetInformationFile(fd::WindowsRawSocket, iosb::Ptr{IO_STATUS_BLOCK}, info::Ptr{UInt8},
                                                length(info)::UInt32, class::Cint)::Cint
    ntsuccess(status) || failed("NtSetInformationFile", doserror(status))
    nothing
end

Base.mkdir(base::LocalFileBase, path::WindowsPath; mode::Integer = 0o777) =
    opened(Returns(nothing), base, path, FILE_LIST_DIRECTORY, FILE_CREATE, FILE_DIRECTORY_FILE)

function Base.rm(base::LocalFileBase, path::WindowsPath; recursive::Bool = false)
    recursive && return removetree(base, path)
    opened(fd -> setinformation(fd, FILE_DISPOSITION_INFORMATION, UInt8[true]), base, path, DELETE) # marked, and gone once closed
end

function Base.touch(base::LocalFileBase, path::WindowsPath)
    close(open(base, path; write = true, create = true, truncate = false))
    utime(base, path, time(), time())
end

# `FILE_RENAME_INFORMATION` and `FILE_LINK_INFORMATION`: whether to replace, the directory to resolve from, and the name
function destination(tobase::LocalFileBase, topath::WindowsPath, replace::Bool)
    root, wname = target(tobase, topath)
    info = zeros(UInt8, 20 + 2 * length(wname))
    info[1] = replace
    GC.@preserve info wname begin
        unsafe_store!(Ptr{UInt}(pointer(info, 9)), UInt(rootpointer(root)))
        unsafe_store!(Ptr{UInt32}(pointer(info, 17)), 2 * length(wname))
        unsafe_copyto!(Ptr{UInt16}(pointer(info, 21)), pointer(wname), length(wname))
    end
    info
end

Base.rename(base::LocalFileBase, path::WindowsPath, tobase::LocalFileBase, topath::WindowsPath; replace::Bool = true) =
    opened(fd -> GC.@preserve(tobase, setinformation(fd, FILE_RENAME_INFORMATION, destination(tobase, topath, replace))), base, path, DELETE)

# Metadata

# `FILE_BASIC_INFORMATION`: four times and the attributes, of which a zero leaves what is there
function setbasic(fd, atime::Real, mtime::Real, attributes::Integer)
    stamp(time) = if iszero(time) Int64(0) else round(Int64, time * 1e7) + FILETIME_EPOCH_OFFSET end
    setinformation(fd, FILE_BASIC_INFORMATION, collect(reinterpret(UInt8, Int64[0, stamp(atime), stamp(mtime), 0, attributes])))
end

# All there is of a mode is whether the file may be written to
function setwritable(fd::LocalFileHandle, mode::Integer)
    current = fileinformation(fd)[1]
    wanted = if iszero(mode & 0o200) current | FILE_ATTRIBUTE_READONLY else current & ~FILE_ATTRIBUTE_READONLY end
    setbasic(fd, 0, 0, if iszero(wanted) FILE_ATTRIBUTE_NORMAL else wanted end)
end

function reopened(f::F, hdl::LocalFileHandle, desired::UInt32) where {F}
    other = reopen(hdl, desired)
    try
        f(other)
    finally
        other === hdl || close(other)
    end
end

const ATTRIBUTE_ACCESS = FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES

Base.chmod(base::LocalFileBase, path::WindowsPath, mode::Integer) = opened(fd -> setwritable(LocalFileHandle(fd, ATTRIBUTE_ACCESS, true), mode), base, path, ATTRIBUTE_ACCESS)
Base.chmod(hdl::LocalFileHandle, mode::Integer) = reopened(fd -> setwritable(fd, mode), hdl, ATTRIBUTE_ACCESS)
utime(base::LocalFileBase, path::WindowsPath, atime::Real, mtime::Real) = opened(fd -> setbasic(fd, atime, mtime, 0), base, path, ATTRIBUTE_ACCESS)
utime(hdl::LocalFileHandle, atime::Real, mtime::Real) = reopened(fd -> setbasic(fd, atime, mtime, 0), hdl, ATTRIBUTE_ACCESS)

# Links

const FSCTL_GET_REPARSE_POINT = 0x000900A8
const IO_REPARSE_TAG_SYMLINK = 0xA000000C
const SYMBOLIC_LINK_FLAG_DIRECTORY, SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE = 0x1, 0x2

# What Win32 calls that take only paths are given
fullpath(::LocalFilesystem, path::WindowsPath) = String(path)
fullpath(hdl::LocalFileHandle, path::WindowsPath) = string(finalpath(hdl), '\\', String(path))

# `REPARSE_DATA_BUFFER`, in which a symbolic link has flags before its names and a junction has not
function reparsetarget(fd)
    data, returned = zeros(UInt8, 16384), Ref{UInt32}(0)
    ok = @ccall "kernel32".DeviceIoControl(fd::WindowsRawSocket, FSCTL_GET_REPARSE_POINT::UInt32, C_NULL::Ptr{Cvoid}, 0::UInt32,
                                           data::Ptr{UInt8}, length(data)::UInt32, returned::Ptr{UInt32}, C_NULL::Ptr{Cvoid})::Cint
    iszero(ok) && failed("DeviceIoControl")
    field(offset) = Int(only(reinterpret(UInt16, data[offset + 1:offset + 2])))
    names = if only(reinterpret(UInt32, data[1:4])) == IO_REPARSE_TAG_SYMLINK 20 else 16 end
    offset, len = if iszero(field(14)); (field(8), field(10)) else (field(12), field(14)) end
    chopprefix(transcode(String, collect(reinterpret(UInt16, data[names + offset + 1:names + offset + len]))), "\\??\\")
end

linktext(base::LocalFileBase, path::WindowsPath) = String(opened(reparsetarget, base, path, FILE_READ_ATTRIBUTES))
linktext(hdl::LocalFileHandle) = String(reparsetarget(hdl))

# Windows itself drops a name with the `..` after it, as a path does
Base.realpath(base::LocalFileBase, text::AbstractString) = realpath(directory(base, WindowsPath(text)))

function Base.symlink(base::LocalFileBase, path::WindowsPath, text::String)
    target = WindowsPath(text)
    directory = isdir(if isabsolute(target) stat(LocalFilesystem(), target) else stat(base, joinpath(something(parent(path), path), target)) end)
    flags = SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE | SYMBOLIC_LINK_FLAG_DIRECTORY * directory
    ok = @ccall "kernel32".CreateSymbolicLinkW(Base.cwstring(fullpath(base, path))::Ptr{UInt16},
                                               Base.cwstring(text)::Ptr{UInt16}, flags::UInt32)::UInt8
    iszero(ok) && failed("CreateSymbolicLinkW")
    nothing
end

Base.hardlink(base::LocalFileBase, path::WindowsPath, tobase::LocalFileBase, topath::WindowsPath) =
    opened(fd -> GC.@preserve(tobase, setinformation(fd, FILE_LINK_INFORMATION, destination(tobase, topath, false))), base, path, FILE_READ_ATTRIBUTES)

function copyfile(base::LocalFileBase, path::WindowsPath, tobase::LocalFileBase, topath::WindowsPath)
    ok = @ccall "kernel32".CopyFileW(Base.cwstring(fullpath(base, path))::Ptr{UInt16}, Base.cwstring(fullpath(tobase, topath))::Ptr{UInt16}, 1::Cint)::Cint # which fails where there is something already
    iszero(ok) && failed("CopyFileW")
    nothing
end
