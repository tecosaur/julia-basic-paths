"""
    ReadOnlyFilesystem(fs::AbstractFilesystem) <: LayerFilesystem

The filesystem `fs`, with every modification refused as `EROFS`.
"""
struct ReadOnlyFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle} <: LayerFilesystem{F, LayerHandle{ReadOnlyFilesystem{F, H}, H}}
    fs::F
    ReadOnlyFilesystem(fs::F) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}} = new{F, H}(fs)
end

Base.isreadonly(::ReadOnlyFilesystem) = true

const ReadOnlyBase = LayerBase{<:ReadOnlyFilesystem}
const ReadOnlyResource = Union{LayerHandle{<:ReadOnlyFilesystem}, LayerEntry{<:ReadOnlyFilesystem}}

for f in (:mkdir, :touch, :rm)
    @eval Base.$f(base::ReadOnlyBase, path::AbstractPath; kwargs...) = unsupported($(string(f)), base, path)
end

for f in (:rename, :hardlink)
    @eval Base.$f(base::ReadOnlyBase, path::AbstractPath, ::LayerBase, ::AbstractPath; kwargs...) = unsupported($(string(f)), base, path)
end

for (f, arguments) in METADATA
    @eval $f(base::ReadOnlyBase, path::AbstractPath, $(arguments...)) = unsupported($(string(f)), base, path)
    @eval $f(hdl::LayerHandle{<:ReadOnlyFilesystem}, $(arguments...)) = unsupported($(string(f)), hdl, "")
end

Base.symlink(::AbstractString, base::ReadOnlyBase, path::AbstractPath) = unsupported("symlink", base, path)

checkreading(operation::String, fs::ReadOnlyFilesystem, path; kwargs...) =
    modifies(openoptions(; kwargs...)) && unsupported(operation, fs, path)

function handle(base::ReadOnlyBase, path::AbstractPath; read::Bool = false, write::Bool = false, kwargs...)
    checkreading("handle", filesystem(base), path; read, write)
    outer(filesystem(base), handle(inner(base), path; read, kwargs...))
end

function handle(entry::LayerEntry{<:ReadOnlyFilesystem}; read::Bool = false, write::Bool = false)
    checkreading("handle", entry.layer, basename(entry); read, write)
    outer(entry.layer, handle(entry.entry; read))
end

function Base.open(base::ReadOnlyBase, path::AbstractPath; kwargs...)
    checkreading("open", filesystem(base), path; kwargs...)
    open(inner(base), path; kwargs...)
end

function Base.open(resource::ReadOnlyResource; kwargs...)
    checkreading("open", filesystem(resource), resource; kwargs...)
    open(inner(resource); kwargs...)
end
