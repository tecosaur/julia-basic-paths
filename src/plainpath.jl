"""
    PlainPath <: AbstractPath{SubString{String}}

A `PlainPath` is composed of string segments separated by a particular (ASCII)
character, and no more than $(2^16 - 1) bytes long.

# Interface

```
separator(::Type{<:PlainPath}) -> Char
String(path::PlainPath) -> String
```

You can skip implementing the `String` method if you implement
the generic backed methods:

```
genericpath(path::PlainPath) -> GenericPlainPath | GenexicPlainPathBuf
T(path::GenericPlainPath{T}) -> T
T(path::GenericPlainPathBuf{T}) -> T
```

By implementing these methods, the [`AbstractPath`](@ref) interface is also
implemented by fallback `PlainPath` methods that assume generic backing.
Otherwise, you must implement the `AbstractPath` interface.

Optionally, a `PlainPath` can be extended with the concept of self and parent
reference segments:
```
pseudoself(::Type{<:PlainPath}) -> String
pseudoparent(::Type{<:PlainPath}) -> String
```
"""
abstract type PlainPath{L} <: AbstractPath{SubString{String}, L} end

"""
    separator(::Type{<:PlainPath}) -> Char
    separator(::PlainPath) -> Char

Return the separator used in paths of the given type.

It is assumed that the separator is exactly one byte long.

!!! note
     Part of the [`PlainPath`](@ref) interface.
"""
separator(::TP) where {TP <: PlainPath} = separator(TP)

"""
    separatorbyte(::Type{<:PlainPath}) -> UInt8

Return the separator byte used in paths of the given type.

!!! warning
     This is a helper method for efficient generic implementations
     of [`PlainPath`](@ref), and is not intended for general use.
"""
separatorbyte(::Type{TP}) where {TP <: PlainPath} = UInt8(separator(TP))

"""
    pseudoself(::Type{<:PlainPath}) -> Union{String, Nothing}

Return the self-reference segment for paths of the given type, if it exists.
"""
pseudoself(::Type{<:PlainPath}) = nothing

"""
    pseudoparent(::Type{<:PlainPath}) -> Union{String, Nothing}

Return the parent-reference segment for paths of the given type, if it exists.
"""
pseudoparent(::Type{<:PlainPath}) = nothing

# Some nice general methods

Base.convert(::Type{String}, p::PlainPath) = String(p)

Base.:(==)(a::P, b::P) where {P <: PlainPath} = String(a) == String(b)

Base.hash(p::P, h::UInt) where {P <: PlainPath} = hash(String(p), hash(P, h))

# One comparison of bytes, and then of the byte at which a segment would have to end
function Base.startswith(a::P, b::P) where {P <: PlainPath}
    astr, bstr = String(a), String(b)
    na, nb = ncodeunits(astr), ncodeunits(bstr)
    alike = na >= nb && (GC.@preserve astr bstr iszero(Base.memcmp(pointer(astr), pointer(bstr), nb)))
    alike && (na == nb || codeunit(astr, nb + 1) == separatorbyte(P) || codeunit(bstr, nb) == separatorbyte(P)) && return true
    # Every relative path that does not go up is within `.`
    bstr == pseudoself(P) && !isabsolute(a) && first(a) != pseudoparent(P)
end

# The order of containment: a path comes before those that lie within it
Base.:(<)(a::P, b::P) where {P <: PlainPath} = a != b && startswith(b, a)
Base.:(>)(a::P, b::P) where {P <: PlainPath} = b < a

function Base.endswith(a::P, b::P) where {P <: PlainPath}
    astr, bstr = String(a), String(b)
    na, nb = ncodeunits(astr), ncodeunits(bstr)
    na >= nb && (GC.@preserve astr bstr iszero(Base.memcmp(pointer(astr, na - nb + 1), pointer(bstr), nb))) || return false
    na == nb || codeunit(astr, na - nb) == separatorbyte(P)
end

Base.print(io::IO, p::PlainPath) = print(io, String(p))
Base.broadcastable(p::PlainPath) = Ref(p)
Base.arg_gen(p::PlainPath{Unhandleable}) = [String(p)]
Base.cconvert(::Type{Cstring}, p::PlainPath{Unhandleable}) = String(p)
Base.cconvert(::Type{Ptr{UInt8}}, p::PlainPath{Unhandleable}) = String(p)

# Exceptions

abstract type PathException{T} <: Exception end

struct InsufficientParents{T <: AbstractPath} <: PathException{T}
    path::T
    needed::Int
end

function Base.showerror(io::IO, e::InsufficientParents{T}) where {T}
    nth(n::Int) = if n % 10 == 1
        "st"
    elseif n % 10 == 2
        "nd"
    elseif n % 10 == 3
        "rd"
    else "th" end
    if e.needed == 1
        print(io, "Tried to acquire the parent of a path with no parent: $(string(e.path)).")
    else
        print(io, "Tried to acquire the $(e.needed)$(nth(e.needed)) parent of the path $(string(e.path)), which only has $(length(e.path)-1) parents.")
    end
end

struct EmptyPath{T <: AbstractPath} <: PathException{T} end

struct InvalidSegment{T <: PlainPath} <: PathException{T}
    segment::String
    issue::Symbol
    particular::Union{Nothing, Char, String}
    InvalidSegment{T}(segment::AbstractString, issue::Symbol, particular::Union{Nothing, Char, String}) where {T <: PlainPath} =
        new{T}(String(segment), issue, particular)
end

InvalidSegment{T}(segment, issue) where {T <: PlainPath} =
    InvalidSegment{T}(segment, issue, nothing)

function Base.showerror(io::IO, e::InvalidSegment{T}) where {T}
    description = if e.issue == :empty
        "is empty"
    elseif e.issue == :reserved
        "is reserved"
    elseif e.issue == :separator
        "contains the separator character"
    elseif e.issue == :suffix
        "cannot end with the character"
    elseif e.issue == :char
        "contains the reserved character"
    else
        "is invalid"
    end
    print(io, "Invalid segment in $T: ")
    show(io, e.segment)
    print(io, ' ', description)
    if isnothing(e.particular)
        print(io, '.')
    else
        print(io, ' ')
        show(io, e.particular)
        print(io, '.')
    end
end
