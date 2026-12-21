struct LayerHandle{L, H <: AbstractFileHandle} <: AbstractFileHandle{L, LayerHandle{L, H}}
    layer::L
    handle::H
end

"""
    LayerFilesystem{F, H} <: AbstractFilesystem{H}

Abstract type for a filesystem that presents another, of type `F`: the one
`inner(layer)` gives, which is its field `fs` unless that is overridden.

Every operation of a layer is that operation of the filesystem within, with the
handles and entries that come back wrapped as the layer's own (`LayerHandle` and
`LayerEntry`), so that nothing reached through a layer escapes it. A layer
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

struct LayerEntry{L, H <: AbstractFileHandle, E <: AbstractResolvable{H}} <: AbstractResolvable{LayerHandle{L, H}}
    layer::L
    entry::E
    LayerEntry(layer::L, entry::E) where {L, H <: AbstractFileHandle, E <: AbstractResolvable{H}} = new{L, H, E}(layer, entry)
end

const LayerBase{L <: LayerFilesystem} = Union{L, LayerHandle{L}}

inner(layer::LayerFilesystem) = layer.fs
inner(hdl::LayerHandle) = hdl.handle
inner(entry::LayerEntry) = entry.entry

filesystem(hdl::LayerHandle) = hdl.layer
filesystem(entry::LayerEntry) = entry.layer

outer(layer::LayerFilesystem, hdl::AbstractFileHandle) = LayerHandle(layer, hdl)
outer(layer::LayerFilesystem, path::FilePath) = FilePath(layer, path.path)
outer(layer::LayerFilesystem, path::RelativePath{<:AbstractFileHandle}) = RelativePath(outer(layer, path.parent), path.path)
outer(::LayerFilesystem, ::Nothing) = nothing
outer(layer::LayerFilesystem, entries) = Iterators.map(entry -> LayerEntry(layer, entry), entries)

const Layered = Union{LayerHandle, LayerEntry}

# From a base

handle(base::LayerBase, path::AbstractPath; kwargs...) = outer(filesystem(base), handle(inner(base), path; kwargs...))
children(base::LayerBase, path::AbstractPath) = outer(filesystem(base), children(inner(base), path))

for f in (:stat, :lstat, :readlink, :open, :isreadable, :iswritable, :isexecutable, :mkdir, :touch, :rm)
    @eval Base.$f(base::LayerBase, path::AbstractPath; kwargs...) = $f(inner(base), path; kwargs...)
end

Base.symlink(target::PlainPath, base::LayerBase, path::AbstractPath) = symlink(target, inner(base), path)

for f in (:rename, :hardlink)
    @eval function Base.$f(base::LayerBase, path::AbstractPath, tobase::LayerBase, topath::AbstractPath; kwargs...)
        filesystem(base) === filesystem(tobase) || throw(SystemError($(string(f)), Libc.EXDEV))
        Base.$f(inner(base), path, inner(tobase), topath; kwargs...)
    end
end

for (f, arguments) in METADATA
    names = map(argument -> first(argument.args), arguments)
    @eval $f(base::LayerBase, path::AbstractPath, $(arguments...)) = $f(inner(base), path, $(names...))
    @eval $f(hdl::LayerHandle, $(arguments...)) = $f(hdl.handle, $(names...))
end

# Of a handle or entry

handle(entry::LayerEntry; kwargs...) = outer(entry.layer, handle(entry.entry; kwargs...))
children(resource::Layered) = outer(filesystem(resource), children(inner(resource)))

for f in (:stat, :lstat, :readlink, :open, :islink, :isreadable, :iswritable, :isexecutable)
    @eval Base.$f(resource::Layered; kwargs...) = $f(inner(resource); kwargs...)
end

Base.isopen(hdl::LayerHandle) = isopen(hdl.handle)
Base.close(hdl::LayerHandle) = close(hdl.handle)

Base.basename(entry::LayerEntry) = basename(entry.entry)
listedkind(entry::LayerEntry) = listedkind(entry.entry)
Base.parent(entry::LayerEntry) = outer(entry.layer, parent(entry.entry))
Base.joinpath(entry::LayerEntry, rest::PlainPath{Unhandleable}...) = outer(entry.layer, joinpath(entry.entry, rest...))

for f in (:ispath, :isdir, :isfile, :isfifo, :issocket, :ischardev, :isblockdev, :filemode, :filesize, :mtime, :ctime)
    @eval Base.$f(entry::LayerEntry) = $f(entry.entry)
end

function Base.show(io::IO, resource::Layered)
    print(io, nameof(typeof(filesystem(resource))), '(')
    show(io, inner(resource))
    print(io, ')')
end

Base.close(layer::LayerFilesystem) = close(inner(layer))
