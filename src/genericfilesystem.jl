# What every filesystem can do by way of the interface, and what is done where one has no method of its own

isabsolute(::AbstractFileHandle) = true

Base.isopen(::AbstractFileHandle) = true
Base.close(::AbstractFileHandle) = nothing

Base.close(::AbstractFilesystem) = nothing

Base.pathof(hdl::AbstractFileHandle) = unsupported("pathof", hdl, "")
Base.hardlink(hdl::AbstractFileHandle, ::FilesystemBase, ::AbstractPath) = unsupported("hardlink", hdl, "")

# Each operation, for a filesystem with no method of its own for it

for f in (:handle, :children, :linktext, :(Base.stat), :(Base.lstat), :(Base.open), :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable),
          :(Base.mkdir), :(Base.touch), :(Base.rm))
    @eval $f(base::FilesystemBase, path::AbstractPath; kwargs...) = genericop($f, base, path; kwargs...)
end

for f in (:linktext, :(Base.stat), :(Base.lstat), :(Base.open), :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable))
    @eval $f(hdl::AbstractFileHandle; kwargs...) = genericop($f, hdl; kwargs...)
end

Base.symlink(base::FilesystemBase, path::AbstractPath, text::String) = genericop(symlink, base, path, text)
Base.chmod(base::FilesystemBase, path::AbstractPath, mode::Integer) = genericop(chmod, base, path, mode)
Base.chmod(hdl::AbstractFileHandle, mode::Integer) = genericop(chmod, hdl, mode)
Base.chown(base::FilesystemBase, path::AbstractPath, owner::Integer, group::Integer) = genericop(chown, base, path, owner, group)
Base.chown(hdl::AbstractFileHandle, owner::Integer, group::Integer) = genericop(chown, hdl, owner, group)
utime(base::FilesystemBase, path::AbstractPath, atime::Real, mtime::Real) = genericop(utime, base, path, atime, mtime)
utime(hdl::AbstractFileHandle, atime::Real, mtime::Real) = genericop(utime, hdl, atime, mtime)

Base.rename(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath; kwargs...) =
    transfer(Base.rename, base, path, tobase, topath; kwargs...)
Base.hardlink(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath) =
    transfer(hardlink, base, path, tobase, topath)

"""
    genericop(f, base, path, arguments...; kwargs...)
    genericop(f, handle, settings...; kwargs...)

Do the operation `f` of the interface on a `path` from `base`, or on what a
`handle` is of, in the way that every operation without a method of its own is
done for that kind of base.

It is the one method to define for a kind of base that does the same with every
operation, whatever that is: a [`PassthroughFilesystem`](@ref) asks the
filesystem within, and a [`PathBacked`](@ref) handle its filesystem by path.
For any other, `f` is done by way of `stat` if it can be, and is otherwise an
[`UnsupportedOperation`](@ref).
"""
genericop(f::Fn, base::FilesystemBase, path::AbstractPath, arguments...; kwargs...) where {Fn} = fallback(f, base, path)
genericop(f::Fn, hdl::AbstractFileHandle, settings::Real...; kwargs...) where {Fn} = fallback(f, hdl)

fallback(f::Fn, base::FilesystemBase, path...) where {Fn} = unsupported(f, base, something(path..., ""))
fallback(::typeof(linktext), base::FilesystemBase, path...) = unsupported("readlink", base, something(path..., ""))
fallback(::typeof(lstat), base::FilesystemBase, path...) = stat(base, path...)
fallback(::typeof(isreadable), base::FilesystemBase, path...) = !iszero(uperm(stat(base, path...)) & 0x04)
fallback(::typeof(iswritable), base::FilesystemBase, path...) = !iszero(uperm(stat(base, path...)) & 0x02)
fallback(::typeof(isexecutable), base::FilesystemBase, path...) = !iszero(uperm(stat(base, path...)) & 0x01)

# As `genericop`, for an operation from one path to another. Between two filesystems it is `EXDEV`, whatever they support
function transfer(f::Fn, base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath; kwargs...) where {Fn}
    filesystem(base) === filesystem(tobase) || failed(String(nameof(f)), path, Libc.EXDEV)
    fallback(f, base, path)
end

# The names of the `entries` of a directory, read at once so that the listing holds nothing open on it after
function entrynames(entries)
    try
        [String(basename(entry)) for entry in entries]
    finally
        donewith(entries)
    end
end

entrynames(::Nothing) = String[]
donewith(entries) = nothing

function removetree(base::FilesystemBase, path::P) where {P <: AbstractPath}
    if isdir(lstat(base, path))
        dir = handle(base, path; follow = false)
        try
            foreach(name -> removetree(dir, P(name)), entrynames(children(dir)))
        finally
            close(dir)
        end
    end
    rm(base, path)
end

function Base.mkpath(base::FilesystemBase, path::AbstractPath; mode::Integer = 0o777)
    st = stat(base, path)
    isdir(st) && return
    ispath(st) && failed("mkpath", path, Libc.EEXIST)
    above = parent(path)
    isnothing(above) || mkpath(base, above; mode)
    try
        mkdir(base, path; mode)
    catch err # made by another in the meantime
        err isa ExistingPath && isdir(stat(base, path)) || rethrow()
    end
    nothing
end

# The flags that the keyword arguments of `open` amount to, and whether they are to modify the file
openoptions(; lock::Bool = true, mode::Integer = 0, exclusive::Bool = false, kwargs...) = Base.open_flags(; kwargs...)
modifies(opts::NamedTuple) = opts.write || opts.create || opts.truncate || opts.append

Base.truncate(base::FilesystemBase, path::AbstractPath, size::Integer) =
    open(io -> (truncate(io, size); nothing), base, path; write = true, create = false, truncate = false)
Base.truncate(hdl::AbstractFileHandle, size::Integer) =
    open(io -> (truncate(io, size); nothing), hdl; write = true, create = false, truncate = false)

function copyfile(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath)
    mode = filemode(stat(base, path)) & 0o777
    open(base, path) do from
        open(to -> write(to, from), tobase, topath; write = true, create = true, exclusive = true, mode)
    end
    nothing
end

# On anything that can be resolved

Base.arg_gen(path::Path) =
    throw(ArgumentError("Cannot pass $path to a command, which cannot see into a $(nameof(typeof(filesystem(path)))). Copy it to a local path, or pipe its contents."))

Base.read(path::Path) = open(contents, path)
Base.read(path::Path, ::Type{String}) = String(read(path))
Base.read(path::Path, ::Type{T}) where {T} = open(io -> read(io, T), path)
Base.read!(path::Path, array::AbstractArray) = open(io -> read!(io, array), path)

# The whole of what `io`, which has just been opened, reads
contents(io::IO) = read(io)

for f in (:readline, :readlines, :countlines)
    @eval Base.$f(path::Path; kwargs...) = open(io -> $f(io; kwargs...), path)
end
Base.readuntil(path::Path, delim; kwargs...) = open(io -> readuntil(io, delim; kwargs...), path)
Base.copyuntil(out::IO, path::Path, delim; kwargs...) = open(io -> copyuntil(out, io, delim; kwargs...), path)
Base.copyline(out::IO, path::Path; kwargs...) = open(io -> copyline(out, io; kwargs...), path)

function Base.eachline(path::Path; keep::Bool = false)
    io = open(path)
    Base.EachLine(io; ondone = () -> close(io), keep)
end

# Status

# The kinds of file, as the bits of a POSIX mode
const S_IFMT, S_IFIFO, S_IFCHR, S_IFDIR = 0o170000, 0o010000, 0o020000, 0o040000
const S_IFBLK, S_IFREG, S_IFLNK, S_IFSOCK = 0o060000, 0o100000, 0o120000, 0o140000

Base.ispath(st::AbstractStatus) = !iszero(filemode(st) & S_IFMT)
Base.ctime(st::AbstractStatus) = mtime(st)

const KINDS = (:isdir => S_IFDIR, :isfile => S_IFREG, :islink => S_IFLNK, :isfifo => S_IFIFO, :issocket => S_IFSOCK,
               :ischardev => S_IFCHR, :isblockdev => S_IFBLK)

for (f, kind) in KINDS
    @eval Base.$f(st::AbstractStatus) = filemode(st) & S_IFMT == $kind
end

for (f, shift) in ((:uperm, 6), (:gperm, 3), (:operm, 0))
    @eval Base.$f(st::AbstractStatus) = UInt8(filemode(st) >> $shift & 0x07)
end

for (f, bit) in ((:issetuid, 0o4000), (:issetgid, 0o2000), (:issticky, 0o1000))
    @eval Base.$f(st::AbstractStatus) = !iszero(filemode(st) & $bit)
end

function Base.show(io::IO, st::AbstractStatus)
    kind = if !ispath(st) "absent" elseif isfile(st) "file" elseif isdir(st) "directory" elseif islink(st) "link" else "special" end
    print(io, nameof(typeof(st)), '(', kind)
    ispath(st) && print(io, ", ", filesize(st), " bytes, mode 0o", string(filemode(st) & 0o7777; base = 8, pad = 3))
    print(io, ')')
end

Base.samefile(a::AbstractStatus, b::AbstractStatus) = !isnothing(fileid(a)) && fileid(a) == fileid(b)

const STATUS_KINDS = (file = (S_IFREG, 0o644), directory = (S_IFDIR, 0o755), link = (S_IFLNK, 0o777), absent = (0x0000, 0o000))

"""
    FileStatus(kind::Symbol; size = 0, mtime = 0.0, permissions) <: AbstractStatus

The status of a `:file`, a `:directory` or a `:link` of `size` bytes, last
changed at `mtime`, or of a path that is `:absent`. The `permissions` are
`0o644` for a file and `0o755` for a directory unless given.

# Examples

```julia
Base.stat(store::Store, path::PosixPath) =
    if haskey(store, path) FileStatus(:file; size = length(store[path])) else FileStatus(:absent) end
```
"""
struct FileStatus <: AbstractStatus
    mode::UInt16
    size::Int64
    mtime::Float64
end

function FileStatus(kind::Symbol; size::Integer = 0, mtime::Real = 0.0, permissions::Union{Integer, Nothing} = nothing)
    haskey(STATUS_KINDS, kind) ||
        throw(ArgumentError("Cannot make the status of a `:$kind`. A `FileStatus` is of a `:file`, a `:directory`, a `:link`, or a path that is `:absent`."))
    type, usual = STATUS_KINDS[kind]
    FileStatus(type | something(permissions, usual), size, mtime)
end

Base.filemode(st::FileStatus) = UInt(st.mode)
Base.filesize(st::FileStatus) = st.size
Base.mtime(st::FileStatus) = st.mtime

"""
    PosixStat <: AbstractStatus
    PosixStat(st::AbstractStatus)

The record that a POSIX filesystem keeps of a file, with the fields of Base's
`StatStruct`: `device`, `inode`, `mode`, `nlink`, `uid`, `gid`, `rdev`, `size`,
`blksize`, `blocks`, `mtime` and `ctime`. All are zero for a path that leads
nowhere.

`PosixStat(st)` gives the record for any status, with zero for what `st` does
not tell.
"""
struct PosixStat <: AbstractStatus
    device::UInt
    inode::UInt
    mode::UInt
    nlink::Int
    uid::UInt
    gid::UInt
    rdev::UInt
    size::Int64
    blksize::Int64
    blocks::Int64
    mtime::Float64
    ctime::Float64
end

PosixStat(st::PosixStat) = st

function PosixStat(st::AbstractStatus)
    device, inode = @something fileid(st) (UInt(0), UInt(0))
    PosixStat(device, inode, UInt(filemode(st)), Int(ispath(st)), 0, 0, 0, filesize(st), 0, 0, mtime(st), ctime(st))
end

Base.filemode(st::PosixStat) = st.mode
Base.filesize(st::PosixStat) = st.size
Base.mtime(st::PosixStat) = st.mtime
Base.ctime(st::PosixStat) = st.ctime
fileid(st::PosixStat) = if !iszero(st.inode) st.device, st.inode end

"""
    absent() -> PosixStat

What `stat` and `lstat` give of a path that leads nowhere: a status that is not
`ispath`.
"""
absent() = PosixStat(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.0, 0.0)

# With BufferIO.jl

"""
    reader(f, file::Path)
    writer(f, file::Path)

Call `f` with a `BufReader` or `BufWriter` of [BufferIO.jl](https://github.com/BioJulia/BufferIO.jl)
for `file`, and close it after. This needs BufferIO to be loaded.

A `writer` for a path has the file be what is written, as `write` does. For a
handle it writes over what is there, and keeps the rest.

A handle on the local filesystem that was taken to `read` or `write` is read
and written by position, and so each reader and writer has its own: any number
can use the one handle at once. In other filesystems they are as the streams
that `open` gives.

# Examples

```julia
using Paths, BufferIO

Paths.reader(p"data.txt") do io
    count(isempty, line_views(io))
end
```
"""
function reader end

@doc (@doc reader) function writer end

unloaded(name) = throw(ArgumentError("`Paths.$name` gives a `Buf$(uppercasefirst(name))` of BufferIO.jl, which is not loaded. Load it with `using BufferIO`."))
reader(::Any...) = unloaded("reader")
writer(::Any...) = unloaded("writer")
