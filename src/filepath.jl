"""
    FilePath{F <: AbstractFilesystem, P <: PlainPath, H} <: PlainPath{H}
    FilePath(fs::AbstractFilesystem, path::PlainPath)

The pure path `path` located within the filesystem `fs`, resolvable to one of
its handles (of type `H`).

This is the path type of every filesystem. Path operations act on `path` and
keep `fs`; paths of different filesystems are never equal and cannot be joined.

`H` is determined by `F`, and so can be left off: `FilePath{F, P}` matches the
paths of `F`. That form is not a concrete type, though. In signatures and fields
prefer [`Path`](@ref) or a type parameter, and where the concrete type is
wanted use an alias such as `LocalFilepath`.

# Examples

```julia
path = FilePath(MemoryFilesystem(), PosixPath("/a/b"))
parent(path) # the path `/a`, within the same filesystem
```
"""
struct FilePath{F <: AbstractFilesystem, P <: PlainPath{Unhandleable}, H <: AbstractFileHandle} <: PlainPath{H}
    fs::F
    path::P
    FilePath(fs::F, path::P) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}, P <: PlainPath{Unhandleable}} =
        new{F, P, H}(fs, path)
end

filesystem(path::FilePath) = path.fs
genericpath(path::FilePath) = genericpath(path.path)

"""
    puretype(path::PlainPath) -> Type{<:PlainPath}
    puretype(::Type{<:PlainPath}) -> Type{<:PlainPath}

The type of the pure path that `path` is, or that it locates within a filesystem.
"""
puretype(path::PlainPath) = puretype(typeof(path))
puretype(::Type{P}) where {P <: PlainPath{Unhandleable}} = P
puretype(::Type{<:FilePath{<:Any, P}}) where {P} = P

separator(::Type{<:FilePath{<:Any, P}}) where {P} = separator(P)
pseudoself(::Type{<:FilePath{<:Any, P}}) where {P} = pseudoself(P)
pseudoparent(::Type{<:FilePath{<:Any, P}}) where {P} = pseudoparent(P)

Base.convert(::Type{P}, path::FilePath{<:Any, P}) where {P <: PlainPath{Unhandleable}} = path.path

validate_path(E::Type{<:InvalidSegment}, ::Type{<:FilePath{<:Any, P}}, segment::AbstractString, multipart::Bool = true) where {P} =
    validate_path(E, P, segment, multipart)

function root(path::FilePath)
    pure = root(path.path)
    isnothing(pure) && return
    FilePath(path.fs, pure)
end

function Base.parent(path::FilePath)
    pure = parent(path.path)
    isnothing(pure) && return
    FilePath(path.fs, pure)
end

Base.joinpath(a::FilePath, b::PlainPath) = FilePath(a.fs, joinpath(a.path, b))

function Base.joinpath(a::FilePath, b::FilePath)
    a.fs === b.fs ||
        throw(ArgumentError("Cannot join $a with $b, a path of a different filesystem. Join with its pure path (`convert($(typeof(b.path)), path)`) instead, if it should be reinterpreted within the first filesystem."))
    FilePath(a.fs, joinpath(a.path, b.path))
end

Base.joinpath(a::PlainPath, b::FilePath) =
    throw(ArgumentError("Cannot join $b, a path within a filesystem, onto the pure path $a. Join its pure path (`convert($(typeof(b.path)), path)`) instead."))

Base.:(==)(a::T, b::T) where {T <: FilePath} = a.fs === b.fs && a.path == b.path
Base.hash(path::FilePath, h::UInt) = hash(path.path, hash(path.fs, h))

# Filesystem operations

const LocatedPath = Union{FilePath, RelativePath}

base(path::FilePath) = path.fs
base(path::RelativePath) = path.parent

# Reading

for f in (:handle, :children, :(Base.stat), :(Base.open), :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable))
    @eval $f(path::LocatedPath; kwargs...) = $f(base(path), path.path; kwargs...)
end

Base.read(path::LocatedPath) = open(read, path)
Base.read(path::LocatedPath, ::Type{T}) where {T} = open(io -> read(io, T), path)

# As in Base, a path that leads nowhere is not anything, where its `stat` is an error
function trystat(statfn::F, path::LocatedPath) where {F}
    try
        statfn(path)
    catch err
        err isa SystemError && err.errnum in (Libc.ENOENT, Libc.ENOTDIR) || rethrow()
        nothing
    end
end

for f in (:ispath, :isdir, :isfile, :isfifo, :issocket, :ischardev, :isblockdev)
    @eval Base.$f(path::LocatedPath) = (st = trystat(stat, path); !isnothing(st) && $f(st))
end

for f in (:filemode, :filesize, :mtime, :ctime, :uperm, :gperm, :operm, :issetuid, :issetgid, :issticky)
    @eval Base.$f(path::LocatedPath) = $f(stat(path))
end

# Writing

for f in (:mkdir, :touch, :rm)
    @eval Base.$f(path::LocatedPath; kwargs...) = (Base.$f(base(path), path.path; kwargs...); path)
end

Base.rename(src::LocatedPath, dst::LocatedPath) = (Base.rename(base(src), src.path, base(dst), dst.path); dst)
Base.write(path::LocatedPath, data) = open(io -> write(io, data), path; write = true, create = true, truncate = true)

# Links

Base.lstat(path::LocatedPath) = lstat(base(path), path.path)
Base.islink(path::LocatedPath) = (st = trystat(lstat, path); !isnothing(st) && islink(st))
Base.symlink(target::AbstractString, link::LocatedPath) = (symlink(target, base(link), link.path); link)
Base.hardlink(src::LocatedPath, dst::LocatedPath) = (hardlink(base(src), src.path, base(dst), dst.path); dst)
