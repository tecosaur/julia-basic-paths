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

Base.cconvert(::Type{RawFD}, ::LocalFilesystem) = RawFD(AT_FDCWD)

function openfd(base::LocalBase, name, flags::Integer, mode::Integer = 0)
    fd = @ccall gc_safe = true openat(base::RawFD, name::Ptr{UInt8}, (flags | O_CLOEXEC)::Cint; mode::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && failed("open", name)
    fd
end

accessflags(read::Bool, write::Bool) =
    if read && write O_RDWR elseif write O_WRONLY elseif read O_RDONLY else O_PATH end

function handle(base::LocalBase, path::PosixPath; read::Bool = false, write::Bool = false, follow::Bool = true)
    flags = accessflags(read, write) | if follow 0 else O_LINK end
    finalizer(close, LocalFileHandle(openfd(base, path, flags), flags, true))
end

function Base.close(hdl::LocalFileHandle)
    hdl.open || return
    hdl.open = false
    (@ccall close(hdl.fd::RawFD)::Cint) < 0 && failed("close", "")
    nothing
end

# Another descriptor for what `fd` has open, at its start. The two share a position
function dupfd(fd::Descriptor)
    copy = @ccall gc_safe = true fcntl(fd::RawFD, F_DUPFD_CLOEXEC::Cint; 0::Cint)::RawFD
    reinterpret(Int32, copy) < 0 && failed("open", "")
    @ccall gc_safe = true lseek(copy::RawFD, 0::Int64, 0::Cint)::Int64 # which a pipe refuses, having no positions
    copy
end

function reopen(hdl::LocalFileHandle, flags::Integer)
    isopen(hdl) || return hdl # Downstream methods should check for open-ness
    hdl.flags == flags && return hdl
    newfd = reopenfd(hdl, flags)
    reinterpret(Int32, newfd) < 0 && failed("open", "")
    LocalFileHandle(newfd, flags, true)
end

# A path as the kernel gives it: absolute, and already in the form that a `PosixPath` keeps
kernelpath(path::String) = LocalFilepath(PosixPath(GenericPlainPath{PosixPath}(path, 1)))
# What has been removed is nowhere, for which Linux gives a path that says so, and other systems none
descriptorpath(fd::Descriptor) = (path = handlepath(fd); kernelpath(if isempty(path) "/ (deleted)" else path end))

function cwd()
    buf = Vector{UInt8}(undef, 256)
    while @ccall(getcwd(buf::Ptr{UInt8}, length(buf)::Csize_t)::Ptr{UInt8}) == C_NULL
        Libc.errno() == Libc.ERANGE || failed("cwd", "")
        resize!(buf, 2 * length(buf))
    end
    kernelpath(GC.@preserve buf unsafe_string(pointer(buf)))
end

lastpath(hdl::LocalFileHandle) = descriptorpath(hdl)

function Base.show(io::IO, hdl::LocalFileHandle)
    show(io, handle)
    print(io, '(')
    show(io, lastpath(hdl))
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
    checkopen(hdl)
    flags = openflags(; kwargs...)
    fd = if hdl.flags == flags dupfd(hdl) else reopen(hdl, flags).fd end
    io = fdio(STREAM_NAME, reinterpret(Int32, fd), true)
    io._dolock = lock
    io
end

function openio(base::LocalBase, name, label::String = STREAM_NAME; lock::Bool = true, mode::Integer = 0o666, kwargs...)
    fd = openfd(base, name, openflags(; kwargs...), mode)
    io = fdio(label, reinterpret(Int32, fd), true)
    io._dolock = lock
    io
end

Base.open(base::LocalBase, path::PosixPath; kwargs...) = openio(base, path, String(path); kwargs...)

# Reading and writing, during which other threads can collect garbage, as they cannot while an `IOStream` does either

const MAX_TRANSFER = 0x7ffff000 # as much as Linux reads or writes at once, where macOS refuses more
const COPY_BUFFER_BYTES = 65536
const UNSIZED_BYTES = 4096 # to begin with for what does not tell its size

# How many bytes `f(position)` read or wrote, and the position after them. What has no positions has `nothing` for one
function transferred(f::F, operation::String, position::Union{Int, Nothing}) where {F}
    while true
        count = f(position)
        count >= 0 && return Int(count), if !isnothing(position) position + Int(count) end
        err = Libc.errno()
        err == Libc.EINTR && continue
        !isnothing(position) && err in (Libc.ESPIPE, Libc.ENXIO) || failed(operation, "", err)
        position = nothing
    end
end

readsome(fd::Descriptor, dest::Ptr{UInt8}, count::Integer, position::Union{Int, Nothing}) =
    transferred("read", position) do at
        if isnothing(at)
            @ccall gc_safe = true read(fd::RawFD, dest::Ptr{UInt8}, min(count, MAX_TRANSFER)::Csize_t)::Cssize_t
        else
            @ccall gc_safe = true pread(fd::RawFD, dest::Ptr{UInt8}, min(count, MAX_TRANSFER)::Csize_t, at::Int64)::Cssize_t
        end
    end

writesome(fd::Descriptor, from::Ptr{UInt8}, count::Integer, position::Union{Int, Nothing}) =
    transferred("write", position) do at
        if isnothing(at)
            @ccall gc_safe = true write(fd::RawFD, from::Ptr{UInt8}, min(count, MAX_TRANSFER)::Csize_t)::Cssize_t
        else
            @ccall gc_safe = true pwrite(fd::RawFD, from::Ptr{UInt8}, min(count, MAX_TRANSFER)::Csize_t, at::Int64)::Cssize_t
        end
    end

# What was `held` already and then all from `position` on, to the size of the file, or else until there is no more:
# a read that gives less than was asked for is not the last one, for a pipe or a file of `/proc`
function readrest(fd::Descriptor, position::Union{Int, Nothing}, held::AbstractVector{UInt8} = UInt8[])
    filled = length(held)
    size = filled + fdstat(fd).size - something(position, 0)
    sized = size > filled
    bytes = Base.StringVector(if sized size else filled + UNSIZED_BYTES end)
    copyto!(bytes, held)
    while !sized || filled < size
        filled == length(bytes) && resize!(bytes, 2 * filled)
        count, position = GC.@preserve bytes readsome(fd, pointer(bytes, filled + 1), length(bytes) - filled, position)
        iszero(count) && break
        filled += count
    end
    resize!(bytes, filled)
end

# Write all `count` bytes, and give the position after them
function writeall(fd::Descriptor, from::Ptr{UInt8}, count::Integer, position::Union{Int, Nothing})
    put = 0
    while put < count
        n, position = writesome(fd, from + put, count - put, position)
        put += n
    end
    position
end

# `f(fd)`, with `fd` closed after. A system may tell only then that what was written has not been kept
function closing(f::F, fd::RawFD) where {F}
    done = try
        f(fd)
    catch
        @ccall close(fd::RawFD)::Cint
        rethrow()
    end
    checked("close", "", @ccall close(fd::RawFD)::Cint)
    done
end

contents(io::IOStream) = readrest(fd(io), 0)
Base.read(hdl::LocalFileHandle) = if isreading(hdl) readrest(hdl, 0) else open(contents, hdl) end

function Base.read(path::Path{LocalFileHandle})
    withbase(path) do base, at
        closing(fd -> readrest(fd, 0), openfd(base, at, O_RDONLY))
    end
end

const PlainNumber = Union{Base.BitInteger, Base.IEEEFloat}
const PlainArray = Union{Array{<:PlainNumber}, Memory{<:PlainNumber}}
const PlainData = Union{String, SubString{String}, PlainArray}

function readfull!(fd::Descriptor, array::PlainArray)
    filled, position = 0, 0
    GC.@preserve array while filled < sizeof(array)
        count, position = readsome(fd, Ptr{UInt8}(pointer(array)) + filled, sizeof(array) - filled, position)
        iszero(count) && throw(EOFError())
        filled += count
    end
    array
end

Base.read!(hdl::LocalFileHandle, array::PlainArray) = if isreading(hdl) readfull!(hdl, array) else open(io -> read!(io, array), hdl) end
Base.read!(path::Path{LocalFileHandle}, array::PlainArray) =
    withbase((base, at) -> closing(fd -> readfull!(fd, array), openfd(base, at, O_RDONLY)), path)

function Base.write(path::Union{LocalFilepath, LocalRelpath, Entry{LocalFileHandle}}, data::PlainData)
    withbase(path) do base, at
        closing(openfd(base, at, O_WRONLY | O_CREAT | O_TRUNC, 0o666)) do fd
            GC.@preserve data writeall(fd, Ptr{UInt8}(pointer(data)), sizeof(data), nothing)
        end
    end
    sizeof(data)
end

# Stat

statinterpret(si::StatForm) =
    PosixStat(si.dev, si.ino, si.mode, si.nlink, si.uid, si.gid, si.rdev, si.size, si.blksize, si.blocks,
              muladd(si.mnsecs, 1e-9, si.msecs), muladd(si.cnsecs, 1e-9, si.csecs))

function fdstat(fd::Descriptor)
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstat(fd::RawFD, statbuf::Ref{StatForm})::Int32
    err < 0 && failed("stat", "")
    statinterpret(statbuf[])
end

Base.stat(hdl::LocalFileHandle) = fdstat(hdl)

function statat(base::LocalBase, name, flags::Integer)
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstatat(base::RawFD, name::Ptr{UInt8}, statbuf::Ref{StatForm}, flags::Cint)::Int32
    err < 0 || return statinterpret(statbuf[])
    Libc.errno() in (Libc.ENOENT, Libc.ENOTDIR) || failed("stat", name)
    absent()
end

Base.stat(base::LocalBase, path::PosixPath) = statat(base, path, 0)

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

# It is `dir` that is finalized, as the entries hold it when they have outlived the reader
function DirReader(fd::RawFD)
    stream = dirstream(fd)
    DirReader(finalizer(dir -> release(dir, stream), LocalFileHandle(fd, DIRECTORY_FLAGS, true)), stream, acquirebuffer(), 0, 0)
end

# Whether the name at `offset`, which a zero ends, is `.` or `..`
isselforparent(buf::Memory{UInt8}, offset::Int) = @inbounds buf[offset] == UInt8('.') &&
    (iszero(buf[offset + 1]) || buf[offset + 1] == UInt8('.') && iszero(buf[offset + 2]))

Base.isopen(reader::DirReader) = isopen(reader.dir)
Base.IteratorSize(::Type{DirReader}) = Base.SizeUnknown()
Base.eltype(::Type{DirReader}) = Pair{String, UInt16}

Base.show(io::IO, reader::DirReader) =
    print(io, "DirReader(", reader.dir, if isopen(reader) "" else ", closed" end, ")")

function Base.close(reader::DirReader)
    isopen(reader) || return
    @lock DIRENT_BUFFERS_LOCK push!(DIRENT_BUFFERS, reader.buf)
    release(reader.dir, reader.stream)
end

function release(dir::LocalFileHandle, stream::DirStream)
    dir.open || return
    dir.open = false
    closestream(stream) < 0 && failed("close", "")
end

function opendir(from::LocalBase, name, flags::Integer = 0)
    fd = @ccall gc_safe = true openat(from::RawFD, name::Ptr{UInt8}, (DIRECTORY_FLAGS | flags)::Cint; 0::Cint)::RawFD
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
        isselforparent(buf, nameoffset) && continue
        name = GC.@preserve buf unsafe_string(pointer(buf, nameoffset))
        # the types of a directory entry are the kinds of a mode, twelve bits down, and zero where the type is not known
        return name => UInt16(@inbounds buf[dent + DENT_TYPE_OFFSET + 1]) << 12, nothing
    end
end

# Mutation

checked(operation::String, name, ret::Cint) = (ret < 0 && failed(operation, name); nothing)

Base.cd(dir::LocalFileHandle) = checked("cd", "", @ccall fchdir(dir::RawFD)::Cint)

mkdirat(base::LocalBase, path::PosixPath, mode::Integer) = @ccall gc_safe = true mkdirat(base::RawFD, path::Ptr{UInt8}, mode::Cuint)::Cint

Base.mkdir(base::LocalBase, path::PosixPath; mode::Integer = 0o777) = checked("mkdir", path, mkdirat(base, path, mode))

Base.mkpath(base::LocalBase, path::PosixPath; mode::Integer = 0o777) = isdir(stat(base, path)) || mkmissing(base, path, mode)

# Only when a directory cannot be made for want of the one above is that looked to
function mkmissing(base::LocalBase, path::PosixPath, mode::Integer)
    made, above = mkdirat(base, path, mode), parent(path)
    if made < 0 && Libc.errno() == Libc.ENOENT && !isnothing(above)
        mkmissing(base, above, mode)
        made = mkdirat(base, path, mode)
    end
    err = Libc.errno()
    made == 0 || err == Libc.EEXIST && isdir(stat(base, path)) || failed("mkpath", path, err)
end

function Base.touch(base::LocalBase, path::PosixPath)
    iszero(@ccall gc_safe = true utimensat(base::RawFD, path::Ptr{UInt8}, C_NULL::Ptr{Cvoid}, 0::Cint)::Cint) && return
    Libc.errno() == Libc.ENOENT || failed("touch", path)
    closing(Returns(nothing), openfd(base, path, O_WRONLY | O_CREAT, 0o666))
end

Base.rm(base::LocalBase, path::PosixPath; recursive::Bool = false) = removeat(base, path, recursive)
removetree(base::LocalBase, path::PosixPath) = removeat(base, path, true)

# With the `kind` that a listing told, as the type bits of a mode, or zero where that is not known
function removeat(dir::LocalBase, name, recursive::Bool, kind::Integer = 0)
    if kind != S_IFDIR
        iszero(@ccall gc_safe = true unlinkat(dir::RawFD, name::Ptr{UInt8}, 0::Cint)::Cint) && return
        Libc.errno() in (Libc.EISDIR, Libc.EPERM) || failed("rm", name) # a directory, which `unlink` refuses
    end
    if recursive
        reader = opendir(dir, name, O_NOFOLLOW) # should it have become a link since, what that leads to is not to be emptied
        isnothing(reader) && failed("rm", name)
        for (within, itskind) in reader
            removeat(reader.dir, within, true, itskind)
        end
    end
    checked("rm", name, @ccall gc_safe = true unlinkat(dir::RawFD, name::Ptr{UInt8}, AT_REMOVEDIR::Cint)::Cint)
end

function Base.rename(base::LocalBase, path::PosixPath, tobase::LocalBase, topath::PosixPath; replace::Bool = true)
    checked("rename", path, if replace
        @ccall gc_safe = true renameat(base::RawFD, path::Ptr{UInt8}, tobase::RawFD, topath::Ptr{UInt8})::Cint
    else
        renamenew(base, String(path), tobase, String(topath))
    end)
end

# Metadata

timespecs(atime::Real, mtime::Real) =
    Ref((floor(Clong, atime), round(Clong, mod(atime, 1) * 1e9), floor(Clong, mtime), round(Clong, mod(mtime, 1) * 1e9)))

Base.chmod(base::LocalBase, path::PosixPath, mode::Integer) =
    checked("chmod", path, @ccall gc_safe = true fchmodat(base::RawFD, path::Ptr{UInt8}, mode::Cuint, 0::Cint)::Cint)
Base.chown(base::LocalBase, path::PosixPath, owner::Integer, group::Integer) =
    checked("chown", path, @ccall gc_safe = true fchownat(base::RawFD, path::Ptr{UInt8}, (owner % Cuint)::Cuint, (group % Cuint)::Cuint, 0::Cint)::Cint)
utime(base::LocalBase, path::PosixPath, atime::Real, mtime::Real) =
    checked("utime", path, @ccall gc_safe = true utimensat(base::RawFD, path::Ptr{UInt8}, timespecs(atime, mtime)::Ref{NTuple{4, Clong}}, 0::Cint)::Cint)

Base.chmod(hdl::LocalFileHandle, mode::Integer) = checked("chmod", "", handlechmod(hdl, mode))
Base.chown(hdl::LocalFileHandle, owner::Integer, group::Integer) = checked("chown", "", handlechown(hdl, owner % Cuint, group % Cuint))
utime(hdl::LocalFileHandle, atime::Real, mtime::Real) = checked("utime", "", handleutime(hdl, timespecs(atime, mtime)))

function copyfile(base::LocalBase, path::PosixPath, tobase::LocalBase, topath::PosixPath)
    closing(openfd(base, path, O_RDONLY)) do from
        st = fdstat(from)
        closing(openfd(tobase, topath, O_WRONLY | O_CREAT | O_EXCL, filemode(st) & 0o7777)) do to
            kernelcopy(from, to, st.size) || copyrest(from, to)
        end
    end
    nothing
end

# Copy by hand what the kernel will not for these files
function copyrest(from::RawFD, to::RawFD)
    buf = Memory{UInt8}(undef, COPY_BUFFER_BYTES)
    GC.@preserve buf while true
        count = first(readsome(from, pointer(buf), length(buf), nothing))
        iszero(count) && return
        writeall(to, pointer(buf), count, nothing)
    end
end

# Links

Base.lstat(base::LocalBase, path::PosixPath) = statat(base, path, AT_SYMLINK_NOFOLLOW)

Base.symlink(base::LocalBase, path::PosixPath, text::String) =
    checked("symlink", path, @ccall gc_safe = true symlinkat(text::Cstring, base::RawFD, path::Ptr{UInt8})::Cint)

linktext(base::LocalBase, path::PosixPath) = readlinkat(base, path)
linktext(hdl::LocalFileHandle) = handlelink(hdl)

# The kernel resolves the text, and tells where that led
function Base.realpath(base::LocalBase, text::AbstractString)
    fd = @ccall gc_safe = true openat(base::RawFD, text::Cstring, (O_PATH | O_CLOEXEC)::Cint; 0::Cint)::RawFD
    reinterpret(Int32, fd) < 0 && failed("realpath", text)
    try
        descriptorpath(fd)
    finally
        @ccall close(fd::RawFD)::Cint
    end
end

function readlinkat(base::LocalBase, name)
    target = Vector{UInt8}(undef, 256)
    while true
        n = @ccall gc_safe = true readlinkat(base::RawFD, name::Ptr{UInt8}, target::Ptr{UInt8}, length(target)::Csize_t)::Cssize_t
        n < 0 && failed("readlink", name)
        n < length(target) && return String(resize!(target, n))
        resize!(target, 2 * length(target)) # possibly truncated
    end
end

Base.hardlink(base::LocalBase, path::PosixPath, tobase::LocalBase, topath::PosixPath) =
    checked("hardlink", path, @ccall gc_safe = true linkat(base::RawFD, path::Ptr{UInt8}, tobase::RawFD, topath::Ptr{UInt8}, 0::Cint)::Cint)

# From the descriptor itself, which before Linux 6.10 needs privilege and is otherwise `ENOENT`: then through `/proc`
@static if Sys.islinux()
    function Base.hardlink(hdl::LocalFileHandle, tobase::LocalBase, topath::PosixPath)
        direct = @ccall gc_safe = true linkat(hdl::RawFD, ""::Cstring, tobase::RawFD, topath::Ptr{UInt8}, AT_EMPTY_PATH::Cint)::Cint
        (direct == 0 || Libc.errno() != Libc.ENOENT) && return checked("hardlink", topath, direct)
        checked("hardlink", topath, GC.@preserve hdl @ccall gc_safe = true linkat(AT_FDCWD::Cint, procpath(hdl)::Cstring, tobase::RawFD, topath::Ptr{UInt8}, AT_SYMLINK_FOLLOW::Cint)::Cint)
    end
end

# Extra methods: filesystem details

function accessat(base::LocalBase, name, mode::Integer, flags::Integer)
    ret = @ccall gc_safe = true faccessat(base::RawFD, name::Ptr{UInt8}, mode::Cint, flags::Cint)::Int32
    ret ∉ (0, -1) && failed("access", name)
    iszero(ret)
end

for (f, mode) in ((:isreadable, 0x04), (:iswritable, 0x02), (:isexecutable, 0x01))
    @eval Base.$f(hdl::LocalFileHandle) = handleaccess(hdl, $mode)
    @eval Base.$f(base::LocalBase, path::PosixPath) = accessat(base, path, $mode, 0)
end
