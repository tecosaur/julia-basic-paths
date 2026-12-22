abstract type _AbstractResolvable{H} end # Internal implementation detail

"""
    AbstractHandle{H}

Abstract supertype of *handles*, where `H` is the concrete handle type.

A handle refers to a resource itself, such as an open file or directory, where
a path describes a location that is looked up on each use. A handle is made by
resolving an [`AbstractResolvable`](@ref) with [`handle`](@ref). Code that
uses a resource more than once should take a handle, so that each use is of
the same resource (avoiding time-of-check to time-of-use faults).

A handle may wrap a resource of the operating system (a file descriptor) or
one of a virtual filesystem. It stops being valid once closed.
"""
abstract type AbstractHandle{H} <: _AbstractResolvable{AbstractHandle{H}} end

"""
    AbstractResolvable{H <: AbstractHandle}

Abstract type for paths or handles that can be resolved to a `H`.

All non-`AbstractHandle` subtypes must implement [`handle`](@ref).
"""
const AbstractResolvable{H <: AbstractHandle} = _AbstractResolvable{AbstractHandle{H}}

"""
    handle(x::AbstractResolvable{H}) :: H

Resolve `x` into a handle of type `H`.

If `x` is already an `AbstractHandle`, it is returned unmodified. What it can
do was settled when it was taken, so options for it are an `ArgumentError`.
"""
function handle(h::AbstractHandle; options...)
    isempty(options) || throw(ArgumentError("Cannot take a handle with $(join(keys(options), ", ", " and ")) from $h, which is already a handle. Take it from a path."))
    h
end

"""
    handle(f::Function, x::AbstractResolvable; kwargs...)

Resolve `x` into a handle, call `f` with it, and close the handle once `f`
returns or throws. A handle that is given, not made, is left open.
"""
function handle(f::F, x::AbstractResolvable; kwargs...) where {F <: Function}
    hdl = handle(x; kwargs...)
    try
        f(hdl)
    finally
        close(hdl)
    end
end

handle(f::F, hdl::AbstractHandle; options...) where {F <: Function} = f(handle(hdl; options...))

"""
    Unbound <: AbstractHandle

The handle type of a path that is bound to no filesystem, such as a `PosixPath`:
there is nothing for it to be resolved to.
"""
struct Unbound <: AbstractHandle{Unbound} end
