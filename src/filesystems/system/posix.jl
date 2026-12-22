const O_RDONLY, O_WRONLY, O_RDWR = 0, 1, 2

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
    fd = @ccall gc_safe = true openat(dirfd::RawFD, name::Ptr{UInt8}, (flags | O_CLOEXEC)::Cint; 0::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && failed("open", name)
    finalizer(close, LocalFileHandle(fd, flags, true))
end

const LocalBase = Union{LocalFilesystem, LocalFileHandle}

dirfd(::LocalFilesystem) = RawFD(AT_FDCWD)
dirfd(hdl::LocalFileHandle) = (checkopen(hdl); hdl.fd)

accessflags(read::Bool, write::Bool) =
    if read && write O_RDWR elseif write O_WRONLY elseif read O_RDONLY else O_PATH end

handle(base::LocalBase, path::PosixPath; read::Bool = false, write::Bool = false, follow::Bool = true) =
    openat(dirfd(base), path, accessflags(read, write) | if follow 0 else O_LINK end)

function Base.close(hdl::LocalFileHandle)
    hdl.open || return
    hdl.open = false
    (@ccall close(hdl.fd::RawFD)::Cint) < 0 && failed("close", "")
    nothing
end

function reopen(hdl::LocalFileHandle, flags::Integer)
    isopen(hdl) || return hdl # Downstream methods should check for open-ness
    hdl.flags == flags && return hdl
    newfd = reopenfd(hdl.fd, flags)
    reinterpret(Int32, newfd) < 0 && failed("open", "")
    LocalFileHandle(newfd, flags, true)
end

# A path as the kernel gives it: absolute, and already in the form that a `PosixPath` keeps
function kernelpath(path::String)
    lastsep = something(findlast(==(separatorbyte(PosixPath)), codeunits(path)), 0)
    LocalFilepath(PosixPath(GenericPlainPath{PosixPath}(path, 1, ifelse(lastsep > 1, lastsep, 0))))
end

descriptorpath(fd::RawFD) = kernelpath(handlepath(fd))

function cwd()
    buf = Vector{UInt8}(undef, 256)
    while @ccall(getcwd(buf::Ptr{UInt8}, length(buf)::Csize_t)::Ptr{UInt8}) == C_NULL
        Libc.errno() == Libc.ERANGE || failed("cwd", "")
        resize!(buf, 2 * length(buf))
    end
    kernelpath(GC.@preserve buf unsafe_string(pointer(buf)))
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
        O_RDWR
    elseif opts.write
        O_WRONLY
    else
        O_RDONLY
    end
    opts.create && (flags |= O_CREAT)
    exclusive && (flags |= O_EXCL)
    opts.append && (flags |= O_APPEND)
    opts.truncate && (flags |= O_TRUNC)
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
    flags = openflags(; kwargs...) | O_CLOEXEC
    fd = @ccall gc_safe = true openat(dirfd::RawFD, name::Ptr{UInt8}, flags::Cint; mode::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && failed("open", name)
    io = fdio(label, reinterpret(Int32, fd), true)
    io._dolock = lock
    io
end

Base.open(base::LocalBase, path::PosixPath; kwargs...) = openio(dirfd(base), path, String(path); kwargs...)

# Stat

statinterpret(si::StatForm) =
    PosixStat(si.dev, si.ino, si.mode, si.nlink, si.uid, si.gid, si.rdev, si.size, si.blksize, si.blocks,
              muladd(si.mnsecs, 1e-9, si.msecs), muladd(si.cnsecs, 1e-9, si.csecs))

function Base.stat(hdl::LocalFileHandle)
    checkopen(hdl)
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstat(hdl.fd::Cint, statbuf::Ref{StatForm})::Int32
    err < 0 && failed("stat", "")
    statinterpret(statbuf[])
end

function statat(dirfd::RawFD, name, flags::Integer)
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstatat(dirfd::RawFD, name::Ptr{UInt8}, statbuf::Ref{StatForm}, flags::Cint)::Int32
    err < 0 || return statinterpret(statbuf[])
    Libc.errno() in (Libc.ENOENT, Libc.ENOTDIR) || failed("stat", name)
    absent()
end

Base.stat(base::LocalBase, path::PosixPath) = statat(dirfd(base), path, 0)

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

const DIRECTORY_FLAGS = O_RDONLY | O_DIRECTORY | O_CLOEXEC

const DIRENT_BUFFER_BYTES = 32768
const DIRENT_BUFFERS = Memory{UInt8}[]
const DIRENT_BUFFERS_LOCK = ReentrantLock()

function acquirebuffer()
    @lock DIRENT_BUFFERS_LOCK if isempty(DIRENT_BUFFERS) Memory{UInt8}(undef, DIRENT_BUFFER_BYTES) else pop!(DIRENT_BUFFERS) end
end

"""
    DirReader

Single-pass iterator over the entries of a directory; closed once exhausted or
by `close`. Iterating a still-open reader again rewinds it.

It gives each name with its kind, and `dir` is its descriptor as a handle,
which the entries are reached through until the reader closes it.
"""
mutable struct DirReader
    const dir::LocalFileHandle
    const stream::DirStream
    const buf::Memory{UInt8}
    pos::Int
    len::Int
end

DirReader(fd::RawFD) = # a finalizer must not take the pool lock, so it drops its buffer instead
    finalizer(reader -> release(reader, false), DirReader(LocalFileHandle(fd, DIRECTORY_FLAGS, true), dirstream(fd), acquirebuffer(), 0, 0))

Base.isopen(reader::DirReader) = isopen(reader.dir)
Base.IteratorSize(::Type{DirReader}) = Base.SizeUnknown()
Base.eltype(::Type{DirReader}) = Pair{String, UInt16}

Base.show(io::IO, reader::DirReader) =
    print(io, "DirReader(", reader.dir, if isopen(reader) "" else ", closed" end, ")")

Base.close(reader::DirReader) = release(reader, true)

function release(reader::DirReader, pool::Bool)
    isopen(reader) || return
    reader.dir.open = false
    pool && @lock DIRENT_BUFFERS_LOCK push!(DIRENT_BUFFERS, reader.buf)
    closestream(reader.stream) < 0 && failed("close", "")
end

function opendir(from::LocalBase, name)
    fd = @ccall gc_safe = true openat(dirfd(from)::RawFD, name::Ptr{UInt8}, DIRECTORY_FLAGS::Cint; 0::Cint)::RawFD
    reinterpret(Int32, fd) >= 0 && return DirReader(fd)
    Libc.errno() in (Libc.ENOTDIR, Libc.ELOOP) || failed("list", name)
    nothing
end

function children(base::LocalBase, path::PosixPath)
    reader = opendir(base, path)
    isnothing(reader) && return
    reader.dir => reader
end

function Base.iterate(reader::DirReader)
    isopen(reader) || throw(ArgumentError("Directory reader is closed; call `children` again to re-read the directory"))
    if !iszero(reader.len) # until it is first filled, a reader is still at the start
        rewind(reader.stream) < 0 && failed("list", "")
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
                n < 0 && failed("list", "", err)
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
        # the types of a directory entry are the kinds of a mode, twelve bits down, and zero where the type is not known
        return name => UInt16(@inbounds buf[dent + DENT_TYPE_OFFSET + 1]) << 12, nothing
    end
end

# Mutation

checked(operation::String, name, ret::Cint) = (ret < 0 && failed(operation, name); nothing)

Base.cd(dir::LocalFileHandle) = checked("cd", "", @ccall fchdir(dirfd(dir)::RawFD)::Cint)

Base.mkdir(base::LocalBase, path::PosixPath; mode::Integer = 0o777) =
    checked("mkdir", path, @ccall gc_safe = true mkdirat(dirfd(base)::RawFD, path::Ptr{UInt8}, mode::Cuint)::Cint)

function Base.touch(base::LocalBase, path::PosixPath)
    dir = dirfd(base)
    iszero(@ccall gc_safe = true utimensat(dir::RawFD, path::Ptr{UInt8}, C_NULL::Ptr{Cvoid}, 0::Cint)::Cint) && return
    Libc.errno() == Libc.ENOENT || failed("touch", path)
    close(openio(dir, path; write = true, create = true, truncate = false))
end

Base.rm(base::LocalBase, path::PosixPath; recursive::Bool = false) = removeat(base, path, recursive)
removetree(base::LocalBase, path::PosixPath) = removeat(base, path, true)

function removeat(dir::LocalBase, name, recursive::Bool)
    iszero(@ccall gc_safe = true unlinkat(dirfd(dir)::RawFD, name::Ptr{UInt8}, 0::Cint)::Cint) && return
    Libc.errno() in (Libc.EISDIR, Libc.EPERM) || failed("rm", name) # a directory, which `unlink` refuses
    if recursive
        reader = opendir(dir, name)
        isnothing(reader) && failed("rm", name)
        for (within, _) in reader
            removeat(reader.dir, within, true)
        end
    end
    checked("rm", name, @ccall gc_safe = true unlinkat(dirfd(dir)::RawFD, name::Ptr{UInt8}, AT_REMOVEDIR::Cint)::Cint)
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

Base.lstat(base::LocalBase, path::PosixPath) = statat(dirfd(base), path, AT_SYMLINK_NOFOLLOW)

Base.symlink(target::String, base::LocalBase, path::PosixPath) =
    checked("symlink", path, @ccall gc_safe = true symlinkat(target::Cstring, dirfd(base)::RawFD, path::Ptr{UInt8})::Cint)

linktext(base::LocalBase, path::PosixPath) = readlinkat(dirfd(base), path)
linktext(hdl::LocalFileHandle) = handlelink(dirfd(hdl))

# The kernel resolves the text, and tells where that led
function Base.realpath(base::LocalBase, text::AbstractString)
    fd = @ccall gc_safe = true openat(dirfd(base)::RawFD, text::Cstring, (O_PATH | O_CLOEXEC)::Cint; 0::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && failed("realpath", text)
    try
        descriptorpath(fd)
    finally
        @ccall close(fd::RawFD)::Cint
    end
end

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

# From the descriptor itself, which before Linux 6.10 needs privilege and is otherwise `ENOENT`: then through `/proc`
@static if Sys.islinux()
    function Base.hardlink(hdl::LocalFileHandle, tobase::LocalBase, topath::PosixPath)
        fd, todir = dirfd(hdl), dirfd(tobase)
        direct = @ccall gc_safe = true linkat(fd::RawFD, ""::Cstring, todir::RawFD, topath::Ptr{UInt8}, AT_EMPTY_PATH::Cint)::Cint
        (direct == 0 || Libc.errno() != Libc.ENOENT) && return checked("hardlink", topath, direct)
        checked("hardlink", topath, @ccall gc_safe = true linkat(AT_FDCWD::Cint, procpath(fd)::Cstring, todir::RawFD, topath::Ptr{UInt8}, AT_SYMLINK_FOLLOW::Cint)::Cint)
    end
end

# Extra methods: filesystem details

function accessat(dirfd::RawFD, name, mode::Integer, flags::Integer)
    ret = @ccall gc_safe = true faccessat(dirfd::RawFD, name::Ptr{UInt8}, mode::Cint, flags::Cint)::Int32
    ret ∉ (0, -1) && failed("access", name)
    iszero(ret)
end

for (f, mode) in ((:isreadable, 0x04), (:iswritable, 0x02), (:isexecutable, 0x01))
    @eval Base.$f(hdl::LocalFileHandle) = handleaccess(dirfd(hdl), $mode)
    @eval Base.$f(base::LocalBase, path::PosixPath) = accessat(dirfd(base), path, $mode, 0)
end
