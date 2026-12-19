# Windows implementation of the AbstractFilesystem interface.
#
# Win32 has no `*at()` family of calls, but `NtCreateFile` accepts a directory handle as `RootDirectory` and
# resolves a name relative to it, as posix `openat` does. Every open here goes through it for that reason.
# xref: https://learn.microsoft.com/en-us/windows/win32/api/winternl/nf-winternl-ntcreatefile

using Base.Libc: WindowsRawSocket
using Base.Filesystem: S_IFDIR, S_IFREG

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

"""
    ntpath(path::AbstractString) -> String

Convert a Win32-style path (`C:\\…`, `\\\\server\\share`) into the NT namespace
(`\\??\\C:\\…`, `\\??\\UNC\\server\\share`) required by `NtCreateFile`.
"""
function ntpath(path::AbstractString)
    startswith(path, "\\\\?\\") && return "\\??\\" * path[5:end] # long-path prefix
    startswith(path, "\\\\") && return "\\??\\UNC\\" * path[3:end]
    "\\??\\" * path
end

"""
    ntopen(root, wname, desired, disposition, options) -> WindowsRawSocket

Open a file via `NtCreateFile`. `wname` is a WTF-16 path resolved against the
directory handle `root` (the Windows analogue of `openat`) or, when `root` is
`C_NULL`, an absolute `\\??\\`-prefixed path.
"""
function ntopen(root::Union{Ptr{Cvoid}, WindowsRawSocket}, wname::Vector{UInt16}, desired::UInt32,
                disposition::UInt32, options::UInt32)
    length(wname) <= 32767 || throw(ArgumentError("NT object names are limited to 32767 characters"))
    len = UInt16(2 * length(wname))
    us = Ref(UNICODE_STRING(len, len, pointer(wname)))
    rootdir = if root isa WindowsRawSocket reinterpret(Ptr{Cvoid}, root) else root end
    attr = Ref(OBJECT_ATTRIBUTES(sizeof(OBJECT_ATTRIBUTES), rootdir,
                                 Base.unsafe_convert(Ptr{UNICODE_STRING}, us),
                                 0, C_NULL, C_NULL))
    iosb = Ref(IO_STATUS_BLOCK(0, 0, 0))
    result = Ref{WindowsRawSocket}()
    status = GC.@preserve us wname begin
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
    ntsuccess(status) && return result[]
    Base.windowserror("NtCreateFile", doserror(status))
end

# Handles

function openat(root::Union{Ptr{Cvoid}, WindowsRawSocket}, wname::Vector{UInt16}, desired::UInt32)
    access, options = if iszero(desired) # attribute-only, for metadata queries and relative opens: the analogue of posix `O_PATH`
        SYNCHRONIZE | FILE_READ_ATTRIBUTES, FILE_OPEN_FOR_BACKUP_INTENT | FILE_OPEN_REPARSE_POINT
    else
        desired | SYNCHRONIZE, FILE_OPEN_FOR_BACKUP_INTENT | FILE_SYNCHRONOUS_IO_NONALERT
    end
    finalizer(close, LocalFileHandle(ntopen(root, wname, access, FILE_OPEN, options), access, true))
end

# Resolving from the filesystem walks the full NT path from the root, so is open to path-component races
const LocalBase = Union{LocalFilesystem, LocalFileHandle}

# The root handle and WTF-16 name that `NtCreateFile` resolves
target(::LocalFilesystem, path::PureLocalFilepath) = C_NULL, transcode(UInt16, ntpath(String(path)))
target(hdl::LocalFileHandle, path::PureLocalFilepath) = (checkopen(hdl); (hdl.fd, transcode(UInt16, String(path))))

access(read::Bool, write::Bool) = GENERIC_READ * read | GENERIC_WRITE * write

"""
    handle(base, path::$PureLocalFilepath; read::Bool = false, write::Bool = false)
    handle(entry::DirEntry; read::Bool = false, write::Bool = false)

Open a `LocalFileHandle` with the requested access (defaulting to none, the
analogue of posix `O_PATH`). Given a `DirEntry`, the name is resolved relative
to the entry's pinned directory handle, not via its full path.

Attribute-only handles (no access) are opened on the reparse point itself
(like posix `O_NOFOLLOW`) and without synchronous IO. IO-capable handles are
opened synchronously and follow symlinks, so that they can back CRT IO.
"""
handle(base::LocalBase, path::PureLocalFilepath; read::Bool = false, write::Bool = false) =
    openat(target(base, path)..., access(read, write))

function Base.close(hdl::LocalFileHandle)
    hdl.open || return
    hdl.open = false
    err = @ccall "kernel32".CloseHandle(hdl.fd::WindowsRawSocket)::Cint
    iszero(err) && Base.windowserror("CloseHandle")
end

function finalpath(hdl::LocalFileHandle)
    checkopen(hdl)
    buf = Vector{UInt16}(undef, 8192) # caps the length of the path; grow it should long paths need supporting
    n = @ccall "kernel32".GetFinalPathNameByHandleW(hdl.fd::WindowsRawSocket,
                                                     buf::Ptr{UInt16}, length(buf)::UInt32,
                                                     UInt32(0)::UInt32)::UInt32 # 0 = VOLUME_NAME_DOS
    iszero(n) && Base.windowserror("GetFinalPathNameByHandleW")
    n > length(buf) && error("Path too long for the name buffer")
    path = transcode(String, view(buf, 1:n))
    startswith(path, "\\\\?\\UNC\\") && return "\\\\" * path[9:end]
    startswith(path, "\\\\?") && return path[5:end]
    path
end

Base.convert(::Type{LocalFilepath}, hdl::LocalFileHandle) = LocalFilepath(PureLocalFilepath(finalpath(hdl)))

Base.show(io::IO, hdl::LocalFileHandle) =
    print(io, "LocalFileHandle(", if isopen(hdl) finalpath(hdl) else "closed" end, ')')

function reopen(hdl::LocalFileHandle, desired::UInt32)
    isopen(hdl) || return hdl # Downstream methods should check for open-ness
    hdl.flags == desired && return hdl
    fd = ntopen(C_NULL, transcode(UInt16, ntpath(finalpath(hdl))), desired | SYNCHRONIZE, FILE_OPEN,
                FILE_OPEN_FOR_BACKUP_INTENT | FILE_SYNCHRONOUS_IO_NONALERT)
    LocalFileHandle(fd, desired, true)
end

# Stat

const BY_HANDLE_FILE_INFORMATION = NTuple{13, UInt32} # sizeof == 52

filetime(lo::UInt32, hi::UInt32) =
    (Int64(UInt64(hi) << 32 | UInt64(lo)) - FILETIME_EPOCH_OFFSET) / 1e7

function fileinformation(hdl::LocalFileHandle)
    checkopen(hdl)
    info = Ref{BY_HANDLE_FILE_INFORMATION}()
    ok = @ccall "kernel32".GetFileInformationByHandle(hdl.fd::WindowsRawSocket,
                                                      info::Ptr{BY_HANDLE_FILE_INFORMATION})::Cint
    iszero(ok) && Base.windowserror("GetFileInformationByHandle")
    info[]
end

function statinterpret(desc::String, info::BY_HANDLE_FILE_INFORMATION, err::Int32)
    attrs, size = info[1], UInt64(info[9]) << 32 | UInt64(info[10])
    perms = if iszero(attrs & FILE_ATTRIBUTE_READONLY) 0o777 else 0o555 end
    mode = if iszero(attrs & FILE_ATTRIBUTE_DIRECTORY) S_IFREG | (perms & 0o666) else S_IFDIR | perms end
    Base.Filesystem.StatStruct(
        desc,
        UInt(info[8]),                        # dev: volume serial number
        UInt(info[12]) << 32 | UInt(info[13]), # ino: file index
        UInt(mode),
        Int(info[11]),                        # nlink
        UInt(0),                              # uid
        UInt(0),                              # gid
        UInt(0),                              # rdev
        Int64(size),
        Int64(4096),                          # blksize
        Int64(cld(size, 512)),                # blocks
        filetime(info[6], info[7]),           # mtime
        filetime(info[2], info[3]),           # ctime
        err)
end

Base.stat(hdl::LocalFileHandle) = statinterpret("<LocalFileHandle>", fileinformation(hdl), Int32(0))

# Handles are opened on the reparse point itself, so `stat` is already `lstat`
Base.islink(hdl::LocalFileHandle) = !iszero(fileinformation(hdl)[1] & FILE_ATTRIBUTE_REPARSE_POINT)

Base.samefile(a::LocalFileHandle, b::LocalFileHandle) = samefile(stat(a), stat(b))

# Opening IO streams

# A duplicate refers to the same file object as its source, and so shares its file position, like a posix `dup`
function duphandle(fd::WindowsRawSocket)
    proc = @ccall "kernel32".GetCurrentProcess()::Ptr{Cvoid}
    dup = Ref{WindowsRawSocket}()
    ok = @ccall "kernel32".DuplicateHandle(proc::Ptr{Cvoid}, fd::WindowsRawSocket,
                                          proc::Ptr{Cvoid}, dup::Ptr{WindowsRawSocket},
                                          0::UInt32, 0::Cint, 0x2::UInt32)::Cint # DUPLICATE_SAME_ACCESS
    iszero(ok) && Base.windowserror("DuplicateHandle")
    dup[]
end

# Takes ownership of `fd`: `_open_osfhandle` transfers the OS handle to the CRT fd, which the stream owns
function crtio(fd::WindowsRawSocket, append::Bool)
    crtfd = ccall(:_open_osfhandle, Cint, (WindowsRawSocket, Cint), fd, CRT_O_BINARY | CRT_O_APPEND * append)
    if crtfd == -1
        @ccall "kernel32".CloseHandle(fd::WindowsRawSocket)::Cint
        throw(SystemError("_open_osfhandle"))
    end
    fdio("<LocalFilesystem>", crtfd, true) # without a name, `fdio` formats one from the descriptor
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
    checkopen(hdl)
    opts = Base.open_flags(; kwargs...)
    access = desiredaccess(opts)
    io = if hdl.flags == access && createdisposition(opts) == FILE_OPEN
        crtio(duphandle(hdl.fd), opts.append) # shares the handle's file position, as when posix reuses the fd
    else
        crtio(reopen(hdl, access).fd, opts.append)
    end
    io._dolock = lock
    io
end

function openio(root::Union{Ptr{Cvoid}, WindowsRawSocket}, name::AbstractString; lock::Bool = true, kwargs...)
    opts = Base.open_flags(; kwargs...)
    io = crtio(ntopen(root, transcode(UInt16, name), desiredaccess(opts), createdisposition(opts),
                      FILE_OPEN_FOR_BACKUP_INTENT | FILE_SYNCHRONOUS_IO_NONALERT),
               opts.append)
    io._dolock = lock
    io
end

Base.open(::LocalFilesystem, path::PureLocalFilepath; kwargs...) = openio(C_NULL, ntpath(String(path)); kwargs...)
Base.open(hdl::LocalFileHandle, path::PureLocalFilepath; kwargs...) = (checkopen(hdl); openio(hdl.fd, String(path); kwargs...))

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
    const dir::LocalFilepath
    const fd::WindowsRawSocket
    const buf::Vector{UInt8}
    open::Bool
    pos::Int
    len::Int
    restart::Bool
end

DirReader(fd::WindowsRawSocket, dir::LocalFilepath) =
    finalizer(close, DirReader(dir, fd, Vector{UInt8}(undef, DIRENT_BUFFER_BYTES), true, 0, 0, true))

Base.isopen(reader::DirReader) = reader.open
Base.IteratorSize(::Type{DirReader}) = Base.SizeUnknown()
Base.eltype(::Type{DirReader}) = DirEntry

Base.show(io::IO, reader::DirReader) =
    print(io, "DirReader(", reader.dir, if isopen(reader) "" else ", closed" end, ")")

function Base.close(reader::DirReader)
    isopen(reader) || return
    reader.open = false
    err = @ccall "kernel32".CloseHandle(reader.fd::WindowsRawSocket)::Cint
    iszero(err) && Base.windowserror("CloseHandle")
end

"""
    DirEntry

An entry of a directory being read by a `DirReader`: a name and the file
attributes reported for it. `relpath(entry)` gives its path relative to the
root of the traversal, `parent(entry)` its directory, and `handle(entry)`
opens it relative to the pinned directory handle, so no path component above
it is re-resolved from the root.
"""
struct DirEntry <: AbstractResolvable{LocalFileHandle}
    reader::DirReader
    name::String
    attrs::UInt32
end

Base.basename(entry::DirEntry) = entry.name
relpath(entry::DirEntry) = joinname(entry.reader.dir, entry.name)
Base.parent(entry::DirEntry) = entry.reader.dir
target(entry::DirEntry) = entry.reader.fd, transcode(UInt16, entry.name)
handle(entry::DirEntry; read::Bool = false, write::Bool = false) = openat(target(entry)..., access(read, write))
Base.open(entry::DirEntry; kwargs...) = openio(entry.reader.fd, entry.name; kwargs...)

Base.show(io::IO, entry::DirEntry) = print(io, "DirEntry(", relpath(entry), ')')

opendir(root::Union{Ptr{Cvoid}, WindowsRawSocket}, wname::Vector{UInt16}, dir::LocalFilepath) =
    DirReader(ntopen(root, wname, DIRECTORY_ACCESS, FILE_OPEN, DIRECTORY_OPTIONS), dir)

children(base::LocalBase, path::PureLocalFilepath) = opendir(target(base, path)..., LocalFilepath(path))
children(entry::DirEntry) = opendir(target(entry)..., relpath(entry))
# An empty name relative to the handle reopens the pinned directory itself (verified; rejected for file objects)
children(hdl::LocalFileHandle) = (checkopen(hdl); opendir(hdl.fd, UInt16[], convert(LocalFilepath, hdl)))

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
                reader.fd::WindowsRawSocket,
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
                Base.windowserror("NtQueryDirectoryFile", doserror(status))
            end
            # A warning status (such as STATUS_NO_MORE_FILES) may still deliver a final batch of records
            reinterpret(UInt32, status) >= 0xC0000000 &&
                Base.windowserror("NtQueryDirectoryFile", doserror(status))
            reader.pos, reader.len = 0, n
        end
        record = reader.pos
        field(offset) = reinterpret(UInt32, view(buf, record + offset + 1:record + offset + 4))[1]
        next = field(FBDI_NEXTENTRY_OFFSET)
        reader.pos = if iszero(next) reader.len else record + Int(next) end
        namelen = field(FBDI_NAMELEN_OFFSET) ÷ sizeof(UInt16)
        name = transcode(String, collect(reinterpret(UInt16, view(buf, record + FBDI_NAME_OFFSET + 1:record + FBDI_NAME_OFFSET + 2 * namelen))))
        (name == "." || name == "..") && continue
        return DirEntry(reader, name, field(FBDI_ATTRS_OFFSET)), nothing
    end
end

Base.islink(entry::DirEntry) = !iszero(entry.attrs & FILE_ATTRIBUTE_REPARSE_POINT)

# The attributes are the `d_type` fast path; a link reports its target, as on posix
Base.isdir(entry::DirEntry) =
    if islink(entry) isdir(stat(entry)) else !iszero(entry.attrs & FILE_ATTRIBUTE_DIRECTORY) end
Base.isfile(entry::DirEntry) =
    if islink(entry) isfile(stat(entry)) else iszero(entry.attrs & FILE_ATTRIBUTE_DIRECTORY) end

function statclose(hdl::LocalFileHandle)
    try
        stat(hdl)
    finally
        close(hdl)
    end
end

# Any real access opens the target of a link, like posix `fstatat` without `AT_SYMLINK_NOFOLLOW`, where no access opens the link itself
Base.stat(base::LocalBase, path::PureLocalFilepath) = statclose(openat(target(base, path)..., FILE_READ_ATTRIBUTES))
Base.lstat(base::LocalBase, path::PureLocalFilepath) = statclose(openat(target(base, path)..., 0x00000000))
Base.stat(entry::DirEntry) = statclose(openat(target(entry)..., FILE_READ_ATTRIBUTES))
Base.lstat(entry::DirEntry) = statclose(openat(target(entry)..., 0x00000000))

# Extra methods: filesystem details
#
# Each asks whether the file's permissions let the current user do this (Base's meaning for paths), never what
# a given handle was opened for. The probe is a throwaway open, as Base's `isreadable` does on Windows. A handle
# has to be probed through its resolved name, as `NtCreateFile` rejects an empty relative name for file objects
# (verified), so for handles the answer is name-based and advisory.

function canopen(root::Union{Ptr{Cvoid}, WindowsRawSocket}, wname::Vector{UInt16}, desired::UInt32)
    hdl = try
        openat(root, wname, desired)
    catch err
        err isa SystemError && return false
        rethrow()
    end
    close(hdl)
    true
end

for (f, desired) in ((:isreadable, GENERIC_READ), (:iswritable, GENERIC_WRITE), (:isexecutable, GENERIC_EXECUTE))
    @eval Base.$f(base::LocalBase, path::PureLocalFilepath) = canopen(target(base, path)..., $desired)
    @eval Base.$f(entry::DirEntry) = canopen(target(entry)..., $desired)
    @eval Base.$f(hdl::LocalFileHandle) = $f(LocalFilesystem(), PureLocalFilepath(finalpath(hdl)))
end
