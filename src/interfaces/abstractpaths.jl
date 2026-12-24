"""
    AbstractPath{T, L}

Abstract type for *paths*, defined by a series of segments of type `T` that
describe a location of type `L`.

This can be thought of as an analogue of `Vector{T}`, with extra semantics, and
in fact can be iterated over and `collect`ed into a `Vector{T}`.

See also: [`PlainPath`](@ref).

# Interface

```
root(path::AbstractPath{T}) -> Union{AbstractPath{T}, Nothing}
parent(path::AbstractPath{T}) -> Union{AbstractPath{T}, Nothing}
basename(path::AbstractPath{T}) -> T
length(path::AbstractPath{T}) -> Int
iterate(path::AbstractPath{T}) -> T...
joinpath(a::AbstractPath{T}, b::AbstractPath{T}) -> AbstractPath{T}
```

Optional methods, with generic implementations derived
from the base interface:

```
isabsolute(path::AbstractPath{T}) -> Bool
```
"""
abstract type AbstractPath{S, H <: AbstractHandle} <: AbstractResolvable{H} end

"""
    RelativePath{H <: AbstractHandle, P <: AbstractPath} <: AbstractResolvable{H}
    RelativePath(parent::AbstractHandle, path::AbstractPath)

The pure, relative `path` located beneath the directory that `parent` is a
handle to. A path literal that begins with a handle is one: `p"\$parent/path"`.

An absolute `path` is an `ArgumentError`, as resolving it would ignore `parent`.
Resolution is not otherwise confined to `parent`: a `path` may lead out of it
through parent segments or symbolic links.
"""
struct RelativePath{H <: AbstractHandle, P <: AbstractPath{<:Any, Unbound}} <: AbstractResolvable{H}
    parent::H
    path::P
    function RelativePath(parent::H, path::P) where {H <: AbstractHandle, P <: AbstractPath{<:Any, Unbound}}
        isabsolute(path) &&
            throw(ArgumentError(string("Cannot locate the absolute path $path relative to a handle, as the handle would be ignored. ",
                                       "Use a relative path, or resolve $path within the filesystem itself.")))
        new{H, P}(parent, path)
    end
end

"""
    root(path::AbstractPath{T}) -> Union{AbstractPath{T}, Nothing}
    root(fs::AbstractFilesystem) -> FilePath

Return the root of the `path`, if it exists, or the path that is the root of the
filesystem `fs`.

!!! note
     Part of the [`AbstractPath`](@ref) interface.
"""
function root end

@doc """
    parent(path::AbstractPath{T}) -> Union{AbstractPath{T}, Nothing}

Return the immediate parent of `path`, if it exists.

!!! note
     Part of the [`AbstractPath`](@ref) interface.
""" Base.parent

@doc """
    basename(path::AbstractPath{T}) -> T

Return the terminal component of `path`.

!!! note
     Part of the [`AbstractPath`](@ref) interface.
""" Base.basename

Base.eltype(::Type{<:AbstractPath{T}}) where {T} = T

# AbstractPath API: optional methods

"""
    isabsolute(path::AbstractPath) -> Bool

Return `true` if `path` is absolute, `false` otherwise.

!!! note
     Optional component of the [`AbstractPath`](@ref) interface.
"""
isabsolute(path::AbstractPath) = !isnothing(root(path))

handle(path::AbstractPath{<:Any, Unbound}; options...) =
    throw(ArgumentError("Cannot take a handle of $(repr(path)), which is a path of no filesystem. Say which it is in with `handle(fs, path)`."))
