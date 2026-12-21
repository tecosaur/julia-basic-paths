# Implementation of the `GenericPlainPath` type and its methods.

struct GenericPlainPath{P <: PlainPath} <: PlainPath{Unhandleable}
    data::String
    rootsep::UInt16
    lastsep::UInt16
    # NOTE: taking padding into account, we have a free extra
    # 4B of memory here we could use for /something/ else.
end

function root(path::GenericPlainPath{P}) where {P <: PlainPath}
    if iszero(path.rootsep)
        nothing
    elseif ncodeunits(path.data) == path.rootsep
        path
    else
        GenericPlainPath{P}(String(Base.raw_substring(path.data, 1, path.rootsep + isone(path.rootsep) - 1)), path.rootsep, 0)
    end
end

isabsolute(path::GenericPlainPath) = !iszero(path.rootsep)

function Base.parent(path::GenericPlainPath{P}) where {P <: PlainPath}
    if iszero(path.lastsep)
        return if iszero(path.rootsep) # Relative, single segment path
            if path.data == pseudoself(P) # Turn "." into ".."
                GenericPlainPath{P}(pseudoparent(P), 0, 0)
            elseif path.data == pseudoparent(P) # Turn ".." into "../.."
                GenericPlainPath{P}(pseudoparent(P) * separator(P) * pseudoparent(P), 0, ncodeunits(pseudoparent(P)) + 1)
            elseif !isnothing(pseudoself(P)) # Parent of "something" is "."
                GenericPlainPath{P}(pseudoself(P), 0, 0)
            end
        elseif ncodeunits(path.data) > path.rootsep # Root + single segment
            root(path)
        end
    elseif basename(path) === nothing # Of the form "../../.."
        GenericPlainPath{P}(path.data * separator(P) * pseudoparent(P), path.rootsep, path.lastsep + ncodeunits(pseudoparent(P)) + 1)
    else # Some multi-segment path
        priorsep = something(findprev(==(separatorbyte(P)), codeunits(path.data), path.lastsep - 1), 0)
        GenericPlainPath{P}(String(Base.raw_substring(path.data, 1, max(1, path.lastsep - 1))), path.rootsep,
                            if priorsep > path.rootsep priorsep else 0 end)
    end
end

function Base.basename(path::GenericPlainPath{P}) where {P <: PlainPath}
    start = if ncodeunits(path.data) > path.rootsep max(path.lastsep, path.rootsep) else path.lastsep end
    bname = Base.raw_substring(path.data, start + 1, ncodeunits(path.data) - start)
    if bname != pseudoparent(P)
        bname
    end
end

function Base.length(path::GenericPlainPath)
    beyond = view(codeunits(path.data), path.rootsep + 1:ncodeunits(path.data))
    !iszero(path.rootsep) + if isempty(beyond) 0 else count(==(separatorbyte(typeof(path))), beyond) + 1 end
end

# The root is one segment, however it is spelt, and each state is the index of the separator before the next
function Base.iterate(path::GenericPlainPath{P}, start::Int = 0) where {P}
    start >= ncodeunits(path.data) && return
    start < path.rootsep && return Base.raw_substring(path.data, 1, min(path.rootsep, ncodeunits(path.data))), Int(path.rootsep)
    stop = something(findnext(==(separatorbyte(P)), codeunits(path.data), start + 1), ncodeunits(path.data) + 1)
    Base.raw_substring(path.data, start + 1, stop - start - 1), stop
end

struct AbsolutePathError{P <: GenericPlainPath} <: Exception
    a::P
    b::P
end

function Base.showerror(io::IO, ex::AbsolutePathError)
    print(io, "AbsolutePathError: Cannot join one path ($(ex.a.data)) with an absolute path ($(ex.b.data))")
end

Base.@assume_effects :foldable function Base.joinpath(a::GenericPlainPath{P}, b::GenericPlainPath{P}) where {P}
    isabsolute(b) && throw(AbsolutePathError(a, b))
    if a.data == pseudoself(P)
        return b
    elseif b.data == pseudoself(P)
        return a
    end
    if ispseudopath(b)
        joinpsudoparent(a, b)
    else
        pathconcat(a, b)
    end
end

"""
    ispseudopath(p::GenericPlainPath{P})

Determine whether `p` either:
- Consists of the pseudoself segment for `P`
- Consists of the psudoparent segment for `P`
- Starts with a psudoparent segment and is immediately
  followed by a separator.

These checks should be sufficient as `GenericPlainPath`s are always represented
in a normalised form.
"""
function ispseudopath(p::GenericPlainPath{P}) where {P}
    p.data == pseudoself(P) && return true
    ppar = pseudoparent(P)
    if isnothing(ppar)
        false
    elseif startswith(p.data, ppar)
        ncodeunits(p.data) == ncodeunits(ppar) ||
            codeunit(p.data, ncodeunits(ppar) + 1) == separatorbyte(P)
    else
        false
    end
end

"""
    pathconcat(a::GenericPlainPath{P}, b::GenericPlainPath{P})

Join paths `a` and `b` together with the path separator of `P`.
"""
function pathconcat(a::GenericPlainPath{P}, b::GenericPlainPath{P}) where {P}
    alen, sep = ncodeunits(a.data), separatorbyte(P)
    cdata, joint = if codeunit(a.data, alen) == sep # a root that is itself a separator
        concat(a.data, b.data), alen
    else
        concat(a.data, sep, b.data), alen + 1
    end
    lastsep = joint + b.lastsep
    GenericPlainPath{P}(cdata, a.rootsep, if lastsep > a.rootsep lastsep else 0 end)
end

"""
    joinpsudoparent(a::GenericPlainPath{P}, b::GenericPlainPath{P})

Join one path (`a`) with another that starts with one or more pseudo-parent segments.

Going above the root of `a` throws an `InsufficientParents` error. This is
deliberately stricter than parsing, where the root is its own parent: a parsed
string is accepted as the operating system would read it, while a join that
escapes its base is more likely a mistake.
"""
Base.@assume_effects :foldable function joinpsudoparent(a::GenericPlainPath{P}, b::GenericPlainPath{P}) where {P}
    sep = separatorbyte(P)
    nparents, bstart = leadingparents(b)
    kept = last(leadingparents(a)) - 2 # the end of the leading `..` segments of `a`, which a `..` in `b` cannot cancel
    aend, extra = ncodeunits(a.data), 0
    for _ in 1:nparents
        if aend > max(a.rootsep, kept)
            aend = max(something(findprev(==(sep), codeunits(a.data), aend), 1) - 1, kept)
        elseif iszero(a.rootsep)
            extra += 1
        else
            throw(InsufficientParents(a, nparents))
        end
    end
    tail, ups = SubString(b.data, bstart), join(Iterators.repeated(pseudoparent(P), extra), separator(P))::String
    body = if isempty(ups) tail elseif isempty(tail) ups else concat(ups, sep, tail) end
    # Back at the root with nothing to add, the result is the root as it is written alone, which may have no separator
    head = if isabsolute(a) && aend <= a.rootsep && isempty(body) root(a).data else SubString(a.data, 1, max(aend, a.rootsep)) end
    cdata = if isempty(head) && isempty(body)
        pseudoself(P)::String
    elseif isempty(head) || isempty(body) || endswith(head, separator(P))
        concat(head, body)
    else
        concat(head, sep, body)
    end
    lastsep = if b.lastsep >= bstart
        b.lastsep + ncodeunits(cdata) - ncodeunits(b.data)
    elseif !isempty(tail) && ncodeunits(cdata) > ncodeunits(tail)
        ncodeunits(cdata) - ncodeunits(tail)
    else
        something(findlast(==(sep), codeunits(cdata)), 0)
    end
    GenericPlainPath{P}(cdata, a.rootsep, if lastsep > a.rootsep lastsep else 0 end)
end

# How many `..` segments `path` begins with, and the index of the byte after them and their separators
function leadingparents(path::GenericPlainPath{P}) where {P}
    (; data), sep, up = path, separatorbyte(P), pseudoparent(P)::String
    count, start, len = 0, 1, ncodeunits(up)
    while start + len - 1 <= ncodeunits(data) && Base.raw_substring(data, start, len) == up &&
          (start + len > ncodeunits(data) || codeunit(data, start + len) == sep)
        count += 1
        start += len + 1
    end
    count, start
end

# Several at once, with one allocation unless one of them is a pseudo-segment or begins with one
function Base.joinpath(a::GenericPlainPath{P}, b::GenericPlainPath{P}, c::GenericPlainPath{P}, rest::Vararg{GenericPlainPath{P}, N}) where {P, N}
    parts, alen = (b, c, rest...), ncodeunits(a.data)
    (a.data == pseudoself(P) || any(part -> isabsolute(part) || ispseudopath(part), parts)) && return foldl(joinpath, parts; init = a)
    head = SubString(a.data, 1, alen - (codeunit(a.data, alen) == separatorbyte(P))) # a root may itself end with a separator
    data = concat(head, separatorbyte(P), map(part -> part.data, parts)...)
    lastsep = ncodeunits(data) - ncodeunits(last(parts).data) + last(parts).lastsep
    GenericPlainPath{P}(data, a.rootsep, if lastsep > a.rootsep lastsep else 0 end)
end

struct UnrelatedPaths{P <: GenericPlainPath} <: PathException{P}
    a::P
    b::P
end

function Base.showerror(io::IO, ex::UnrelatedPaths)
    print(io, "UnrelatedPaths: Cannot express ", ex.a.data, " relative to ", ex.b.data, ": ")
    if isabsolute(ex.a) != isabsolute(ex.b)
        print(io, "one is absolute and the other is relative. Call `abspath` on both first.")
    elseif isabsolute(ex.a)
        print(io, "they have different roots.")
    else
        print(io, ex.b.data, " starts with more `..` segments than ", ex.a.data, ". Call `abspath` on both first.")
    end
end

# One `..` for each segment of `start` after the common prefix, then the rest of `path`
function Base.relpath(path::GenericPlainPath{P}, start::GenericPlainPath{P}) where {P}
    a, b, sep, root, up = path.data, start.data, separatorbyte(P), Int(path.rootsep), pseudoparent(P)
    na, nb = ncodeunits(a) * (a != pseudoself(P)), ncodeunits(b) * (b != pseudoself(P))
    path.rootsep == start.rootsep && (GC.@preserve a b iszero(Base.memcmp(pointer(a), pointer(b), min(root, na, nb)))) || throw(UnrelatedPaths(path, start))
    at, shared = root + 1, root # the first differing byte, and the last separator before it
    while at <= min(na, nb) && codeunit(a, at) == codeunit(b, at)
        codeunit(a, at) == sep && (shared = at)
        at += 1
    end
    astart, bstart = if at > na && at > nb
        at, at
    elseif at > na && codeunit(b, at) == sep
        at, at + 1
    elseif at > nb && codeunit(a, at) == sep
        at + 1, at
    else
        shared + 1, shared + 1
    end
    rest = SubString(a, astart, na)
    ups = if bstart > nb 0 else 1 + count(==(sep), view(codeunits(b), bstart:nb)) end
    if iszero(ups)
        isempty(rest) && return GenericPlainPath{P}(pseudoself(P), 0, 0)
        return GenericPlainPath{P}(String(rest), 0, max(path.lastsep - astart + 1, 0))
    end
    # `start` has leading `..` segments that `path` lacks, so the directories to come back down through are unknown
    isnothing(up) && throw(UnrelatedPaths(path, start))
    startswith(SubString(b, bstart, nb), up) && (bstart + ncodeunits(up) > nb || codeunit(b, bstart + ncodeunits(up)) == sep) &&
        throw(UnrelatedPaths(path, start))
    step = ncodeunits(up) + 1
    out = Base._string_n(ups * step - isempty(rest) + ncodeunits(rest))
    for n in 1:ups
        Base.__unsafe_string!(out, up, (n - 1) * step + 1)
        (n < ups || !isempty(rest)) && GC.@preserve out unsafe_store!(pointer(out, n * step), sep)
    end
    Base.__unsafe_string!(out, rest, ups * step + 1)
    lastsep = if path.lastsep >= astart ups * step + path.lastsep - astart + 1 else (ups - isempty(rest)) * step end
    GenericPlainPath{P}(out, 0, lastsep)
end

# The extension starts at the last `.` of the last segment, unless that is the segment's first byte
function withext(path::GenericPlainPath{P}, ext::AbstractString) where {P}
    nameless() = throw(ArgumentError("Cannot set an extension on $(path.data): it has no file name."))
    data, name = path.data, @something basename(path) nameless()
    (ncodeunits(data) <= path.rootsep || name == pseudoself(P)) && nameless()
    start = ncodeunits(data) - ncodeunits(name) + 1
    dot = something(findlast(==(UInt8('.')), codeunits(data)), 0)
    stem = SubString(data, 1, if dot > start dot - 1 else ncodeunits(data) end)
    out = if isempty(ext) || startswith(ext, '.') concat(stem, String(ext)) else concat(stem, UInt8('.'), String(ext)) end
    validate_path(P, SubString(out, start), false)
    GenericPlainPath{P}(out, path.rootsep, path.lastsep)
end

const PathText = Union{String, SubString{String}}

function concat(a::PathText, b::PathText)
    out = Base._string_n(ncodeunits(a) + ncodeunits(b))
    Base.__unsafe_string!(out, a, 1)
    Base.__unsafe_string!(out, b, ncodeunits(a) + 1)
    out
end

# `head`, and then each of `parts` after a separator
function concat(head::PathText, sep::UInt8, parts::Vararg{PathText, N}) where {N}
    out, at = Base._string_n(ncodeunits(head) + sum(part -> ncodeunits(part) + 1, parts)), ncodeunits(head)
    Base.__unsafe_string!(out, head, 1)
    for part in parts
        GC.@preserve out unsafe_store!(pointer(out, at + 1), sep)
        Base.__unsafe_string!(out, part, at + 2)
        at += ncodeunits(part) + 1
    end
    out
end

separator(::Type{GenericPlainPath{P}}) where {P <: PlainPath} = separator(P)

Base.String(path::GenericPlainPath) = path.data

# Display

function Base.show(io::IO, path::PlainPath)
    show(io, typeof(path))
    print(io, '(')
    show(io, String(path))
    print(io, ')')
end

# `dir` with the one segment `name` after it, which is taken to be a valid segment and not a pseudo-segment
function joinname(dir::GenericPlainPath{P}, name::Union{String, SubString{String}}) where {P}
    dir.data == pseudoself(P) && return GenericPlainPath{P}(String(name), 0, 0)
    dlen, nlen = ncodeunits(dir.data), ncodeunits(name)
    sep = dlen + (codeunit(dir.data, dlen) != separatorbyte(P))
    out = Base._string_n(sep + nlen)
    GC.@preserve out dir name begin
        unsafe_copyto!(pointer(out), pointer(dir.data), dlen)
        unsafe_store!(pointer(out, sep), separatorbyte(P))
        unsafe_copyto!(pointer(out, sep + 1), pointer(name), nlen)
    end
    GenericPlainPath{P}(out, dir.rootsep, if sep > dir.rootsep sep else 0 end)
end

joinname(dir::PlainPath{Unhandleable}, name::Union{String, SubString{String}}) = rewrap(joinname(genericpath(dir), name))

# The path that is the one segment `name`, which is taken to be valid
segment(::Type{P}, name::String) where {P <: PlainPath{Unhandleable}} = P(GenericPlainPath{P}(name, 0, 0))

# Whether `path` is one name: a single segment that is neither of the pseudo-directories
function isname(path::P) where {P <: PlainPath}
    (; data, rootsep, lastsep) = genericpath(path)
    iszero(rootsep) && iszero(lastsep) && !isempty(data) && data != pseudoself(P) && data != pseudoparent(P)
end

# Optional API

"""
    genericpath(path::PlainPath) -> GenericPlainPath

Return the `GenericPlainPath` backing `path`.

Optional component of the `PlainPath` interface.
"""
function genericpath end

# Generic implementations
root(path::PlainPath) = rewrap(root(genericpath(path)))
Base.parent(path::PlainPath) = rewrap(parent(genericpath(path)))
Base.basename(path::PlainPath) = basename(genericpath(path))
isabsolute(path::PlainPath) = isabsolute(genericpath(path))
Base.length(path::PlainPath) = length(genericpath(path))
Base.iterate(path::PlainPath) = iterate(genericpath(path))
Base.iterate(path::PlainPath, i::Int) = iterate(genericpath(path), i)
Base.String(path::PlainPath) = String(genericpath(path))

pathtype(::GenericPlainPath{P}) where {P} = P
pathtype(path::PlainPath{Unhandleable}) = typeof(path)

rewrap(path::GenericPlainPath{P}) where {P} = P(path)
rewrap(::Nothing) = nothing

"""
    relpath(path::P, start::P) -> P

Return `path` relative to `start`, so that `joinpath(start, relpath(path,
start)) == path`.

The result is computed from the two paths alone, without consulting the
filesystem. When `path` is not inside `start` it begins with `..` segments, and
if `start` passes through a symbolic link, following the result may not reach
`path`.

Both paths must be absolute with the same root, or both relative. Throws
`UnrelatedPaths` otherwise, and when `start` begins with more `..` segments
than `path`.
"""
Base.relpath(path::P, start::P) where {P <: PlainPath{Unhandleable}} = rewrap(relpath(genericpath(path), genericpath(start)))

"""
    withext(path::P, ext::AbstractString) -> P

Return `path` with the extension of its last segment replaced by `ext`. If the
segment has no extension, `ext` is added; if `ext` is empty, the extension is
removed. `ext` may be written with or without its leading `.`.

The extension is defined as in `splitext`: it starts at the last `.` of the
segment, unless that is the segment's first character.

# Examples

```julia
withext(p"notes/draft.txt", "md")  # p"notes/draft.md"
withext(p"archive.tar.gz", "")     # p"archive.tar"
```
"""
withext(path::P, ext::AbstractString) where {P <: PlainPath{Unhandleable}} = rewrap(withext(genericpath(path), ext))

Base.joinpath(path::PlainPath) = path
Base.joinpath(::GenericPlainPath{P}, ::GenericPlainPath{Q}) where {P, Q} =
    throw(ArgumentError("Cannot join a $P with a $Q. Convert one to the type of the other first."))
Base.joinpath(a::PlainPath, b::PlainPath, rest::PlainPath...) = joinpath(joinpath(a, b), rest...)
Base.joinpath(a::P, b::P, c::P, rest::Vararg{P, N}) where {P <: PlainPath{Unhandleable}, N} =
    rewrap(joinpath(genericpath(a), genericpath(b), genericpath(c), map(genericpath, rest)...))
Base.joinpath(a::PlainPath, b::PlainPath) = rewrap(joinpath(genericpath(a), genericpath(b)))
