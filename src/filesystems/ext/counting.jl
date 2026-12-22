"""
    CountingFilesystem(fs::AbstractFilesystem) <: PassthroughFilesystem

The filesystem `fs`, keeping count in `calls` of each operation asked of it, and
of whether it was resolved from the root of the filesystem or from a handle.

Where each operation is a round trip to somewhere far away, these are what an
operation built on them costs.
"""
struct CountingFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle} <: PassthroughFilesystem{F, LayerHandle{CountingFilesystem{F, H}, H}}
    fs::F
    calls::Dict{Tuple{Symbol, Bool}, Int}
    CountingFilesystem(fs::F) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}} = new{F, H}(fs, Dict{Tuple{Symbol, Bool}, Int}())
end

const CountingBase = LayerBase{<:CountingFilesystem}

inner(layer::CountingFilesystem) = layer.fs

function tally!(base, operation::Symbol)
    key = (operation, base isa CountingFilesystem)
    calls = filesystem(base).calls
    calls[key] = get(calls, key, 0) + 1
end

function forward(f::Fn, base::CountingBase, path::AbstractPath, arguments::Vararg{Any, N}; kwargs...) where {Fn, N}
    tally!(base, nameof(f))
    f(inner(base), path, arguments...; kwargs...)
end

function forward(f::Fn, hdl::LayerHandle{<:CountingFilesystem}, settings::Vararg{Real, N}; kwargs...) where {Fn, N}
    tally!(hdl, nameof(f))
    f(inner(hdl), settings...; kwargs...)
end
