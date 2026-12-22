"""
    ReadOnlyFilesystem(fs::AbstractFilesystem) <: PassthroughFilesystem

The filesystem `fs`, with every modification refused as `EROFS`.
"""
struct ReadOnlyFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle} <: PassthroughFilesystem{F, LayerHandle{ReadOnlyFilesystem{F, H}, H}}
    fs::F
    ReadOnlyFilesystem(fs::F) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}} = new{F, H}(fs)
end

inner(layer::ReadOnlyFilesystem) = layer.fs
Base.isreadonly(::ReadOnlyFilesystem) = true

const ReadOnlyBase = LayerBase{<:ReadOnlyFilesystem}

# What is not known to leave things as they are is refused
const Asking = Union{typeof(stat), typeof(lstat), typeof(linktext), typeof(children), typeof(isreadable), typeof(iswritable), typeof(isexecutable)}

forward(f::Fn, base::ReadOnlyBase, path::AbstractPath) where {Fn <: Asking} = f(inner(base), path)
forward(f::Fn, base::ReadOnlyBase, path::AbstractPath, arguments...; kwargs...) where {Fn} = unsupported(f, base, path)
forward(f::Fn, hdl::LayerHandle{<:ReadOnlyFilesystem}, ::Real...) where {Fn <: MetadataSetter} = unsupported(f, hdl, "")
transfer(f::Fn, base::ReadOnlyBase, path::AbstractPath, ::LayerBase, ::AbstractPath; kwargs...) where {Fn} = unsupported(f, base, path)
Base.hardlink(hdl::LayerHandle{<:ReadOnlyFilesystem}, ::LayerBase, ::AbstractPath) = unsupported("hardlink", hdl, "")

checkreading(operation::String, fs::ReadOnlyFilesystem, path; kwargs...) =
    modifies(openoptions(; kwargs...)) && unsupported(operation, fs, path)

function handle(base::ReadOnlyBase, path::AbstractPath; read::Bool = false, write::Bool = false, kwargs...)
    checkreading("handle", filesystem(base), path; read, write)
    outer(filesystem(base), handle(inner(base), path; read, kwargs...))
end

function Base.open(base::ReadOnlyBase, path::AbstractPath; kwargs...)
    checkreading("open", filesystem(base), path; kwargs...)
    open(inner(base), path; kwargs...)
end

function Base.open(hdl::LayerHandle{<:ReadOnlyFilesystem}; kwargs...)
    checkreading("open", hdl.layer, hdl; kwargs...)
    open(hdl.handle; kwargs...)
end
