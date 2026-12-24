struct LayerHandle{L, H <: AbstractFileHandle} <: AbstractFileHandle{L, LayerHandle{L, H}}
    layer::L
    handle::H
end

"""
    PassthroughFilesystem{F, H} <: AbstractFilesystem{H}

Abstract type for a filesystem that presents another, of type `F`, with some
difference: the layer defines `inner(layer)`, which gives that filesystem, and
methods for what differs. Every other operation of the interface is passed on
to the filesystem within.

The methods are for a `LayerBase{<:MyLayer}`, which is the layer or a handle of
it. Handles come back as the layer's own (`LayerHandle`), and entries as reached
through one, so that nothing reached through a layer escapes it. A layer that
does the same with many operations can define [`genericop`](@ref) for them all.

What is made of other operations is made of the layer's own, and not passed on:
a layer with its own `rm` has that called for all that `removetree` removes.
Nor is `close`, as other layers may be over the same filesystem: a layer closes
only what it opened itself.

# Examples

A filesystem that keeps what is removed, by another name:

```julia
struct KeepingFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle} <: PassthroughFilesystem{F, LayerHandle{KeepingFilesystem{F, H}, H}}
    fs::F
    KeepingFilesystem(fs::F) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}} = new{F, H}(fs)
end

inner(layer::KeepingFilesystem) = layer.fs
Base.rm(base::LayerBase{<:KeepingFilesystem}, path::AbstractPath) =
    Base.rename(inner(base), path, inner(base), withext(path, "removed"))
```
"""
abstract type PassthroughFilesystem{F, H <: LayerHandle} <: AbstractFilesystem{H} end

pathtype(::Type{<:PassthroughFilesystem{F}}) where {F} = pathtype(F)

const LayerBase{L <: PassthroughFilesystem} = Union{L, LayerHandle{L}}

inner(hdl::LayerHandle) = hdl.handle

filesystem(hdl::LayerHandle) = hdl.layer

outer(layer::PassthroughFilesystem, hdl::AbstractFileHandle) = LayerHandle(layer, hdl)
outer(layer::PassthroughFilesystem, path::FilePath) = FilePath(layer, path.path)
outer(layer::PassthroughFilesystem, path::RelativePath{<:AbstractFileHandle}) = RelativePath(outer(layer, path.parent), path.path)

# What the filesystem within lists, with its handle to the directory as the layer's
listed(::PassthroughFilesystem, ::Nothing) = nothing
listed(layer::PassthroughFilesystem, (dir, items)::Pair) = LayerHandle(layer, dir) => items

# Whatever a layer has no method for goes to the filesystem within, and what comes back as a handle comes back as the layer's

genericop(f::Fn, base::LayerBase, path::AbstractPath, arguments::Vararg{Any, N}; kwargs...) where {Fn, N} = f(inner(base), path, arguments...; kwargs...)
genericop(f::Fn, hdl::LayerHandle, settings::Vararg{Real, N}; kwargs...) where {Fn, N} = f(hdl.handle, settings...; kwargs...)

handle(base::LayerBase, path::AbstractPath; kwargs...) = outer(filesystem(base), genericop(handle, base, path; kwargs...))
children(base::LayerBase, path::AbstractPath) = listed(filesystem(base), genericop(children, base, path))

function transfer(f::Fn, base::LayerBase, path::AbstractPath, tobase::LayerBase, topath::AbstractPath; kwargs...) where {Fn}
    filesystem(base) === filesystem(tobase) || failed(String(nameof(f)), path, Libc.EXDEV)
    f(inner(base), path, inner(tobase), topath; kwargs...)
end

function Base.hardlink(hdl::LayerHandle, tobase::LayerBase, topath::AbstractPath)
    filesystem(hdl) === filesystem(tobase) || failed("hardlink", topath, Libc.EXDEV)
    hardlink(hdl.handle, inner(tobase), topath)
end

# A layer keeps the paths of what is within it, unless it says otherwise
function Base.pathof(hdl::LayerHandle)
    at = pathof(hdl.handle)
    if !isnothing(at) FilePath(filesystem(hdl), at.path) end
end

Base.isopen(hdl::LayerHandle) = isopen(hdl.handle)
Base.close(hdl::LayerHandle) = close(hdl.handle)

function Base.show(io::IO, hdl::LayerHandle)
    print(io, nameof(typeof(hdl.layer)), '(')
    show(io, hdl.handle)
    print(io, ')')
end
