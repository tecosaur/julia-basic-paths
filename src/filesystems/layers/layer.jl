struct LayerHandle{L, H <: AbstractFileHandle} <: AbstractFileHandle{L, LayerHandle{L, H}}
    layer::L
    handle::H
end

"""
    LayerFilesystem{F, H} <: AbstractFilesystem{H}

Abstract type for a filesystem that presents another, of type `F`: the one
`inner(layer)` gives, which is its field `fs` unless that is overridden.

Every operation of a layer is that operation of the filesystem within, with the
handles that come back wrapped as the layer's own (`LayerHandle`), and entries
given as reached through one, so that nothing reached through a layer escapes it. A layer
changes behaviour by overriding operations for `LayerBase{<:MyLayer}`.

# Examples

```julia
struct MyLayer{F <: AbstractFilesystem, H <: AbstractFileHandle} <: LayerFilesystem{F, LayerHandle{MyLayer{F, H}, H}}
    fs::F
    MyLayer(fs::F) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}} = new{F, H}(fs)
end
```
"""
abstract type LayerFilesystem{F, H <: LayerHandle} <: AbstractFilesystem{H} end

pathtype(::Type{<:LayerFilesystem{F}}) where {F} = pathtype(F)

const LayerBase{L <: LayerFilesystem} = Union{L, LayerHandle{L}}

inner(layer::LayerFilesystem) = layer.fs
inner(hdl::LayerHandle) = hdl.handle

filesystem(hdl::LayerHandle) = hdl.layer

outer(layer::LayerFilesystem, hdl::AbstractFileHandle) = LayerHandle(layer, hdl)
outer(layer::LayerFilesystem, path::FilePath) = FilePath(layer, path.path)
outer(layer::LayerFilesystem, path::RelativePath{<:AbstractFileHandle}) = RelativePath(outer(layer, path.parent), path.path)

# What the filesystem within lists, with its handle to the directory as the layer's
listed(::LayerFilesystem, ::Nothing) = nothing
listed(layer::LayerFilesystem, (dir, items)::Pair) = LayerHandle(layer, dir) => items

# From a base

handle(base::LayerBase, path::AbstractPath; kwargs...) = outer(filesystem(base), handle(inner(base), path; kwargs...))
children(base::LayerBase, path::AbstractPath) = listed(filesystem(base), children(inner(base), path))

for f in (:stat, :lstat, :open, :isreadable, :iswritable, :isexecutable, :mkdir, :touch, :rm)
    @eval Base.$f(base::LayerBase, path::AbstractPath; kwargs...) = $f(inner(base), path; kwargs...)
end

linktext(base::LayerBase, path::AbstractPath) = linktext(inner(base), path)
Base.symlink(target::String, base::LayerBase, path::AbstractPath) = symlink(target, inner(base), path)

for f in (:rename, :hardlink)
    @eval function Base.$f(base::LayerBase, path::AbstractPath, tobase::LayerBase, topath::AbstractPath; kwargs...)
        filesystem(base) === filesystem(tobase) || failed($(string(f)), path, Libc.EXDEV)
        Base.$f(inner(base), path, inner(tobase), topath; kwargs...)
    end
end

function Base.hardlink(hdl::LayerHandle, tobase::LayerBase, topath::AbstractPath)
    filesystem(hdl) === filesystem(tobase) || failed("hardlink", topath, Libc.EXDEV)
    hardlink(hdl.handle, inner(tobase), topath)
end

for (f, arguments) in METADATA
    names = map(argument -> first(argument.args), arguments)
    @eval $f(base::LayerBase, path::AbstractPath, $(arguments...)) = $f(inner(base), path, $(names...))
    @eval $f(hdl::LayerHandle, $(arguments...)) = $f(hdl.handle, $(names...))
end

# Of a handle

for f in (:stat, :lstat, :open, :islink, :isreadable, :iswritable, :isexecutable)
    @eval Base.$f(hdl::LayerHandle; kwargs...) = $f(hdl.handle; kwargs...)
end

linktext(hdl::LayerHandle) = linktext(hdl.handle)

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

Base.close(layer::LayerFilesystem) = close(inner(layer))
