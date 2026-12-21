"""
    CountingFilesystem(fs::AbstractFilesystem) <: LayerFilesystem

The filesystem `fs`, keeping count in `calls` of each operation asked of it, and
of whether it was resolved from the root of the filesystem or from a handle.

Where each operation is a round trip to somewhere far away, these are what an
operation built on them costs.
"""
struct CountingFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle} <: LayerFilesystem{F, LayerHandle{CountingFilesystem{F, H}, H}}
    fs::F
    calls::Dict{Tuple{Symbol, Bool}, Int}
    CountingFilesystem(fs::F) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}} = new{F, H}(fs, Dict{Tuple{Symbol, Bool}, Int}())
end

const CountingBase = LayerBase{<:CountingFilesystem}

function tally!(base, operation::Symbol)
    key = (operation, base isa CountingFilesystem)
    calls = filesystem(base).calls
    calls[key] = get(calls, key, 0) + 1
end

for f in (:handle, :(Base.stat), :(Base.lstat), :(Base.readlink), :(Base.open), :(Base.mkdir), :(Base.touch), :(Base.rm))
    operation = QuoteNode(Symbol(last(split(string(f), '.'))))
    @eval function $f(base::CountingBase, path::AbstractPath; kwargs...)
        tally!(base, $operation)
        @invoke $f(base::LayerBase, path::AbstractPath; kwargs...)
    end
end

function children(base::CountingBase, path::AbstractPath)
    tally!(base, :children)
    @invoke children(base::LayerBase, path::AbstractPath)
end

for f in (:(Base.stat), :(Base.open))
    operation = QuoteNode(Symbol(last(split(string(f), '.'))))
    @eval function $f(hdl::LayerHandle{<:CountingFilesystem}; kwargs...)
        tally!(hdl, $operation)
        @invoke $f(hdl::LayerHandle; kwargs...)
    end
end

function Base.symlink(target::PlainPath, base::CountingBase, path::AbstractPath)
    tally!(base, :symlink)
    @invoke symlink(target::PlainPath, base::LayerBase, path::AbstractPath)
end
