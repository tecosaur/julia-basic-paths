using Base.Filesystem: JL_O_RDONLY, JL_O_WRONLY, JL_O_RDWR, JL_O_CREAT, JL_O_EXCL, JL_O_APPEND, JL_O_TRUNC, JL_O_DIRECTORY, JL_O_CLOEXEC, JL_O_NOFOLLOW

# Each system's file gives the constants, `StatForm` and directory entry layout read here,
# and what the systems do differently: `DirStream`, `reopenfd`, `handlepath`, `handlelink`, `handleaccess`, `kernelcopy`,
# `renamenew`, and `handlechmod`, `handlechown` and `handleutime`.
@static if Sys.islinux()
    include("linux.jl")
elseif Sys.isfreebsd()
    include("freebsd.jl")
elseif Sys.isapple()
    include("darwin.jl")
else
    error("Paths has no local filesystem backend for $(Sys.KERNEL)")
end

Base.cconvert(::Type{RawFD}, hdl::LocalFileHandle) = hdl.fd

function openat(dirfd::RawFD, name, flags::Integer)
    fd = @ccall gc_safe = true openat(dirfd::RawFD, name::Ptr{UInt8}, (flags | JL_O_CLOEXEC)::Cint; 0::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && throw(SystemError("openat"))
    finalizer(close, LocalFileHandle(fd, flags, true))
end

const LocalBase = Union{LocalFilesystem, LocalFileHandle}

dirfd(::LocalFilesystem) = RawFD(AT_FDCWD)
dirfd(hdl::LocalFileHandle) = (checkopen(hdl); hdl.fd)

accessflags(read::Bool, write::Bool) =
    if read && write JL_O_RDWR elseif write JL_O_WRONLY elseif read JL_O_RDONLY else O_PATH end

handle(base::LocalBase, path::PosixPath; read::Bool = false, write::Bool = false, follow::Bool = true) =
    openat(dirfd(base), path, accessflags(read, write) | if follow 0 else O_LINK end)

function Base.close(hdl::LocalFileHandle)
    hdl.open || return
    hdl.open = false
    (@ccall close(hdl.fd::RawFD)::Cint) < 0 && throw(SystemError("close"))
    nothing
end

function reopen(hdl::LocalFileHandle, flags::Integer)
    isopen(hdl) || return hdl # Downstream methods should check for open-ness
    hdl.flags == flags && return hdl
    newfd = reopenfd(hdl.fd, flags)
    reinterpret(Int32, newfd) < 0 && throw(SystemError("open"))
    LocalFileHandle(newfd, flags, true)
end

function descriptorpath(fd::RawFD)
    path = handlepath(fd)
    lastsep = something(findlast(==(separatorbyte(PosixPath)), codeunits(path)), 0)
    LocalFilepath(PosixPath(GenericPlainPath{PosixPath}(path, 1, ifelse(lastsep > 1, lastsep, 0))))
end

Base.convert(::Type{LocalFilepath}, hdl::LocalFileHandle) = (checkopen(hdl); descriptorpath(hdl.fd))

function Base.show(io::IO, hdl::LocalFileHandle)
    show(io, handle)
    print(io, '(')
    show(io, convert(LocalFilepath, hdl))
    print(io, ')')
end

# Opening

function openflags(; read     :: Union{Bool, Nothing} = nothing,
                     write    :: Union{Bool, Nothing} = nothing,
                     create   :: Union{Bool, Nothing} = nothing,
                     truncate :: Union{Bool, Nothing} = nothing,
                     append   :: Union{Bool, Nothing} = nothing,
                     exclusive :: Bool = false)
    opts = Base.open_flags(; read, write, create, truncate, append)
    flags = if opts.read && (opts.write || opts.append)
        JL_O_RDWR
    elseif opts.write
        JL_O_WRONLY
    else
        JL_O_RDONLY
    end
    opts.create && (flags |= JL_O_CREAT)
    exclusive && (flags |= JL_O_EXCL)
    opts.append && (flags |= JL_O_APPEND)
    opts.truncate && (flags |= JL_O_TRUNC)
    flags
end

const STREAM_NAME = "<LocalFilesystem>" # spares `fdio` formatting a name from the descriptor

function Base.open(hdl::LocalFileHandle; lock::Bool = true, kwargs...)
    flags = openflags(; kwargs...)
    own = hdl.flags != flags
    fd = if own reopen(hdl, flags).fd else hdl.fd end
    io = fdio(STREAM_NAME, reinterpret(Int32, fd), own)
    io._dolock = lock
    io
end

function openio(dirfd::RawFD, name, label::String = STREAM_NAME; lock::Bool = true, mode::Integer = 0o666, kwargs...)
    flags = openflags(; kwargs...) | JL_O_CLOEXEC
    fd = @ccall gc_safe = true openat(dirfd::RawFD, name::Ptr{UInt8}, flags::Cint; mode::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && throw(SystemError("openat"))
    io = fdio(label, reinterpret(Int32, fd), true)
    io._dolock = lock
    io
end

Base.open(base::LocalBase, path::PosixPath; kwargs...) = openio(dirfd(base), path, String(path); kwargs...)

# Stat

function statinterpret(desc::Union{String, RawFD}, si::StatForm, err::Int32)
    Base.Filesystem.StatStruct(
        desc,
        UInt(si.dev),
        UInt(si.ino),
        UInt(si.mode),
        Int(si.nlink),
        UInt(si.uid),
        UInt(si.gid),
        UInt(si.rdev),
        Int64(si.size),
        Int64(si.blksize),
        Int64(si.blocks),
        muladd(si.mnsecs, 1e-9, si.msecs),
        muladd(si.cnsecs, 1e-9, si.csecs),
        Int32(err))
end

function Base.stat(hdl::LocalFileHandle)
    checkopen(hdl)
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstat(hdl.fd::Cint, statbuf::Ref{StatForm})::Int32
    err < 0 && throw(SystemError("fstat"))
    statinterpret("<LocalFileHandle>", statbuf[], err)
end

function statat(dirfd::RawFD, name, flags::Integer, desc::String)
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstatat(dirfd::RawFD, name::Ptr{UInt8}, statbuf::Ref{StatForm}, flags::Cint)::Int32
    if err < 0
        Libc.errno() in (Libc.ENOENT, Libc.ENOTDIR) || throw(SystemError("fstatat"))
        return absent(desc, Libc.errno())
    end
    statinterpret(desc, statbuf[], err)
end

Base.stat(base::LocalBase, path::PosixPath) = statat(dirfd(base), path, 0, String(path))

Base.samefile(a::LocalFileHandle, b::LocalFileHandle) = samefile(stat(a), stat(b))

for f in Symbol[
    :ispath,
    :isdir,
    :isfile,
    :isfifo,
    :ischardev,
    :isblockdev,
    :issocket,
    :issetuid,
    :issetgid,
    :issticky,
    :uperm,
    :gperm,
    :operm,
    :filemode,
    :filesize,
    :mtime,
    :ctime,
]
    @eval Base.$f(hdl::LocalFileHandle) = $f(stat(hdl))
end

# Directory iterator

const DIRECTORY_FLAGS = JL_O_RDONLY | JL_O_DIRECTORY | JL_O_CLOEXEC

const DIRENT_BUFFER_BYTES = 32768
const DIRENT_BUFFERS = Memory{UInt8}[]
const DIRENT_BUFFERS_LOCK = ReentrantLock()

function acquirebuffer()
    @lock DIRENT_BUFFERS_LOCK if isempty(DIRENT_BUFFERS) Memory{UInt8}(undef, DIRENT_BUFFER_BYTES) else pop!(DIRENT_BUFFERS) end
end

"""
    DirReader

Single-pass iterator over the entries of the directory `dir`; closed once
exhausted or by `close`. Iterating a still-open reader again rewinds it.

`dir` is an absolute path when the listing began from a path, and a path from
the handle when it began from a handle. An entry is opened and queried from
the reader's descriptor while the reader is open, and by `dir` after.
"""
mutable struct DirReader
    const dir::Union{LocalFilepath, LocalRelpath}
    const fd::RawFD
    const stream::DirStream
    const buf::Memory{UInt8}
    open::Bool
    pos::Int
    len::Int
end

DirReader(fd::RawFD, dir::Union{LocalFilepath, LocalRelpath}) = # a finalizer must not take the pool lock, so it drops its buffer instead
    finalizer(reader -> release(reader, false), DirReader(dir, fd, dirstream(fd), acquirebuffer(), true, 0, 0))

Base.isopen(reader::DirReader) = reader.open
Base.IteratorSize(::Type{DirReader}) = Base.SizeUnknown()
Base.eltype(::Type{DirReader}) = DirEntry

Base.show(io::IO, reader::DirReader) =
    print(io, "DirReader(", reader.dir, if isopen(reader) "" else ", closed" end, ")")

Base.close(reader::DirReader) = release(reader, true)

function release(reader::DirReader, pool::Bool)
    isopen(reader) || return
    reader.open = false
    pool && @lock DIRENT_BUFFERS_LOCK push!(DIRENT_BUFFERS, reader.buf)
    closestream(reader.stream) < 0 && throw(SystemError("close"))
end

"""
    DirEntry

An entry of a directory being read by a `DirReader`: a name and `d_type`
within a known directory. `parent(entry)` is that directory and
`joinpath(entry)` the entry's own path, each absolute or from the handle that
the listing began from. It converts to the `LocalFilepath` of where it is.
"""
struct DirEntry <: AbstractResolvable{LocalFileHandle}
    reader::DirReader
    name::String
    type::UInt8
end

# The descriptor and name to reach an entry by: its reader's while that is open, and its path's after
function target(entry::DirEntry)
    isopen(entry.reader) && return entry.reader.fd, entry.name
    path = joinpath(entry)
    dirfd(base(path)), String(path.path)
end

Base.convert(::Type{LocalFilepath}, entry::DirEntry) = convert(LocalFilepath, joinpath(entry))

Base.basename(entry::DirEntry) = entry.name
Base.parent(entry::DirEntry) = entry.reader.dir
Base.joinpath(entry::DirEntry, rest::PosixPath...) = joinpath(joinname(entry.reader.dir, entry.name), rest...)
handle(entry::DirEntry; read::Bool = false, write::Bool = false) =
    openat(target(entry)..., accessflags(read, write))
Base.open(entry::DirEntry; kwargs...) = openio(target(entry)...; kwargs...)

function Base.show(io::IO, entry::DirEntry)
    print(io, "DirEntry(")
    show(io, LocalFilepath(joinpath(entry).path))
    print(io, ')')
end

function opendir(dirfd::RawFD, name, dir::Union{LocalFilepath, LocalRelpath})
    fd = @ccall gc_safe = true openat(dirfd::RawFD, name::Ptr{UInt8}, DIRECTORY_FLAGS::Cint; 0::Cint)::RawFD
    reinterpret(Int32, fd) >= 0 && return DirReader(fd, dir)
    Libc.errno() in (Libc.ENOTDIR, Libc.ELOOP) || throw(SystemError("openat"))
    nothing
end

children(::LocalFilesystem, path::PosixPath) =
    opendir(RawFD(AT_FDCWD), path, if isabsolute(path) LocalFilepath(path) else joinpath(LocalFilepath(pwd()), path) end)
children(dir::LocalFileHandle, path::PosixPath) = opendir(dirfd(dir), path, RelativePath(dir, path))
children(dir::LocalFileHandle) = children(dir, PosixPath("."))
children(entry::DirEntry) = opendir(target(entry)..., joinpath(entry))

function Base.iterate(reader::DirReader)
    isopen(reader) || throw(ArgumentError("Directory reader is closed; call `children` again to re-read the directory"))
    if !iszero(reader.len) # until it is first filled, a reader is still at the start
        rewind(reader.stream) < 0 && throw(SystemError("rewind"))
        reader.pos, reader.len = 0, 0
    end
    iterate(reader, nothing)
end

function Base.iterate(reader::DirReader, ::Nothing)
    isopen(reader) || return
    buf = reader.buf
    while true
        if reader.pos >= reader.len
            n = readentries(reader.stream, buf)
            if n <= 0
                err = Libc.errno()
                close(reader)
                n < 0 && throw(SystemError("readdir", err))
                return
            end
            reader.pos, reader.len = 0, n
        end
        dent = reader.pos
        reader.pos += @inbounds buf[dent + DENT_RECLEN_OFFSET + 1] | UInt16(buf[dent + DENT_RECLEN_OFFSET + 2]) << 8
        DENT_SKIPS_UNNUMBERED && iszero(GC.@preserve buf unsafe_load(Ptr{UInt64}(pointer(buf, dent + 1)))) && continue
        nameoffset = dent + DENT_NAME_OFFSET + 1
        name = GC.@preserve buf unsafe_string(pointer(buf, nameoffset))
        name in (".", "..") && continue
        return DirEntry(reader, name, @inbounds buf[dent + DENT_TYPE_OFFSET + 1]), nothing
    end
end

const DENT_TYPES = (
    unknown = 0,
    fifo = 1,
    chardev = 2,
    dir = 4,
    blockdev = 6,
    regular = 8,
    link = 10,
    socket = 12,
    whiteout = 14,
)

Base.islink(entry::DirEntry) =
    if entry.type == DENT_TYPES.unknown islink(lstat(entry)) else entry.type == DENT_TYPES.link end

# The types of a directory entry are the kinds of a mode, twelve bits down
listedkind(entry::DirEntry) = if entry.type != DENT_TYPES.unknown UInt16(entry.type) << 12 end

for (func, dtval) in ((:isfifo, :fifo),
                      (:ischardev, :chardev),
                      (:isdir, :dir),
                      (:isblockdev, :blockdev),
                      (:isfile, :regular),
                      (:issocket, :socket))
    @eval function Base.$func(entry::DirEntry)
        if entry.type in (DENT_TYPES.unknown, DENT_TYPES.link)
            $func(stat(entry))
        else
            entry.type == DENT_TYPES.$dtval
        end
    end
end

Base.stat(entry::DirEntry) = statat(target(entry)..., 0, "<DirEntry>")
Base.lstat(entry::DirEntry) = statat(target(entry)..., AT_SYMLINK_NOFOLLOW, "<DirEntry>")

# Mutation

failed(operation::String, name) = throw(SystemError(operation, Libc.errno(), String(name)))
checked(operation::String, name, ret::Cint) = (ret < 0 && failed(operation, name); nothing)

Base.mkdir(base::LocalBase, path::PosixPath; mode::Integer = 0o777) =
    checked("mkdir", path, @ccall gc_safe = true mkdirat(dirfd(base)::RawFD, path::Ptr{UInt8}, mode::Cuint)::Cint)

function Base.touch(base::LocalBase, path::PosixPath)
    dir = dirfd(base)
    iszero(@ccall gc_safe = true utimensat(dir::RawFD, path::Ptr{UInt8}, C_NULL::Ptr{Cvoid}, 0::Cint)::Cint) && return
    Libc.errno() == Libc.ENOENT || failed("touch", path)
    close(openio(dir, path; write = true, create = true, truncate = false))
end

Base.rm(base::LocalBase, path::PosixPath; recursive::Bool = false) = removeat(dirfd(base), path, recursive)
removetree(base::LocalBase, path::PosixPath) = removeat(dirfd(base), path, true)

function removeat(dirfd::RawFD, name, recursive::Bool)
    iszero(@ccall gc_safe = true unlinkat(dirfd::RawFD, name::Ptr{UInt8}, 0::Cint)::Cint) && return
    Libc.errno() in (Libc.EISDIR, Libc.EPERM) || failed("rm", name) # a directory, which `unlink` refuses
    if recursive
        reader = opendir(dirfd, name, LocalFilepath("."))
        isnothing(reader) && failed("rm", name)
        for entry in reader
            removeat(reader.fd, entry.name, true)
        end
    end
    checked("rm", name, @ccall gc_safe = true unlinkat(dirfd::RawFD, name::Ptr{UInt8}, AT_REMOVEDIR::Cint)::Cint)
end

function Base.rename(base::LocalBase, path::PosixPath, tobase::LocalBase, topath::PosixPath; replace::Bool = true)
    from, to = dirfd(base), dirfd(tobase)
    checked("rename", path, if replace
        @ccall gc_safe = true renameat(from::RawFD, path::Ptr{UInt8}, to::RawFD, topath::Ptr{UInt8})::Cint
    else
        renamenew(from, String(path), to, String(topath))
    end)
end

# Metadata

timespecs(atime::Real, mtime::Real) =
    Ref((floor(Clong, atime), round(Clong, mod(atime, 1) * 1e9), floor(Clong, mtime), round(Clong, mod(mtime, 1) * 1e9)))

Base.chmod(base::LocalBase, path::PosixPath, mode::Integer) =
    checked("chmod", path, @ccall gc_safe = true fchmodat(dirfd(base)::RawFD, path::Ptr{UInt8}, mode::Cuint, 0::Cint)::Cint)
Base.chown(base::LocalBase, path::PosixPath, owner::Integer, group::Integer) =
    checked("chown", path, @ccall gc_safe = true fchownat(dirfd(base)::RawFD, path::Ptr{UInt8}, (owner % Cuint)::Cuint, (group % Cuint)::Cuint, 0::Cint)::Cint)
utime(base::LocalBase, path::PosixPath, atime::Real, mtime::Real) =
    checked("utime", path, @ccall gc_safe = true utimensat(dirfd(base)::RawFD, path::Ptr{UInt8}, timespecs(atime, mtime)::Ref{NTuple{4, Clong}}, 0::Cint)::Cint)

Base.chmod(hdl::LocalFileHandle, mode::Integer) = checked("chmod", "", handlechmod(dirfd(hdl), mode))
Base.chown(hdl::LocalFileHandle, owner::Integer, group::Integer) = checked("chown", "", handlechown(dirfd(hdl), owner % Cuint, group % Cuint))
utime(hdl::LocalFileHandle, atime::Real, mtime::Real) = checked("utime", "", handleutime(dirfd(hdl), timespecs(atime, mtime)))

function copyfile(base::LocalBase, path::PosixPath, tobase::LocalBase, topath::PosixPath)
    open(base, path) do from
        open(tobase, topath; write = true, create = true, truncate = true, mode = filemode(stat(from))) do to
            kernelcopy(fd(from), fd(to)) || write(to, from) # by hand, what the kernel will not copy for these files
        end
    end
    nothing
end

# Links

Base.lstat(base::LocalBase, path::PosixPath) = statat(dirfd(base), path, AT_SYMLINK_NOFOLLOW, String(path))

Base.symlink(target::PosixPath, base::LocalBase, path::PosixPath) =
    checked("symlink", path, @ccall gc_safe = true symlinkat(target::Ptr{UInt8}, dirfd(base)::RawFD, path::Ptr{UInt8})::Cint)

Base.readlink(base::LocalBase, path::PosixPath) = PosixPath(readlinkat(dirfd(base), path))
Base.readlink(hdl::LocalFileHandle) = PosixPath(handlelink(dirfd(hdl)))

function readlinkat(dirfd::RawFD, name)
    target = Vector{UInt8}(undef, 256)
    while true
        n = @ccall gc_safe = true readlinkat(dirfd::RawFD, name::Ptr{UInt8}, target::Ptr{UInt8}, length(target)::Csize_t)::Cssize_t
        n < 0 && failed("readlink", name)
        n < length(target) && return String(resize!(target, n))
        resize!(target, 2 * length(target)) # possibly truncated
    end
end

Base.hardlink(base::LocalBase, path::PosixPath, tobase::LocalBase, topath::PosixPath) =
    checked("hardlink", path, @ccall gc_safe = true linkat(dirfd(base)::RawFD, path::Ptr{UInt8}, dirfd(tobase)::RawFD, topath::Ptr{UInt8}, 0::Cint)::Cint)

# Extra methods: filesystem details

function accessat(dirfd::RawFD, name, mode::Integer, flags::Integer)
    ret = @ccall gc_safe = true faccessat(dirfd::RawFD, name::Ptr{UInt8}, mode::Cint, flags::Cint)::Int32
    ret ∉ (0, -1) && throw(SystemError("faccessat"))
    iszero(ret)
end

for (f, mode) in ((:isreadable, 0x04), (:iswritable, 0x02), (:isexecutable, 0x01))
    @eval Base.$f(hdl::LocalFileHandle) = handleaccess(dirfd(hdl), $mode)
    @eval Base.$f(base::LocalBase, path::PosixPath) = accessat(dirfd(base), path, $mode, 0)
    @eval Base.$f(entry::DirEntry) = accessat(target(entry)..., $mode, 0)
end
