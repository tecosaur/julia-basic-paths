"""
    UnionFilesystem{H} <: AbstractFilesystem{H}

Abstract type for a filesystem made of others laid over one another, the
`members(fs)`, the first uppermost. A name is found in the first member that has
it, and a directory is all the directories of that name, down to the first
member that has something else there.

Symbolic links are followed within the union, not within the member that holds
them, so a union resolves each path itself, one component at a time. Its handles
are `PathHandle`s.

A member is known within the union by its index in `members(fs)`, and is asked
through `member(f, fs, index, arguments...)`, which calls `f` on it as the type
that it is.

Where `marks(fs, index)`, the names in that member that begin `.wh.` are not
entries but record removals, as in a container image layer: `.wh.<name>` hides
`<name>` in the members beneath, and `.wh..wh..opq` hides all that is beneath its
directory.
"""
abstract type UnionFilesystem{H} <: AbstractFilesystem{H} end

const WHITEOUT = ".wh."
const OPAQUE = ".wh..wh..opq"

marks(::UnionFilesystem, index::Int) = false

# `f` of the `index`th of `members` and `arguments`, compiled for each member's own type
select(f::F, members::Tuple, index::Int, arguments::Vararg{Any, N}) where {F, N} =
    if isone(index) f(first(members), arguments...) else select(f, Base.tail(members), index - 1, arguments...) end
select(f, ::Tuple{}, index::Int, arguments...) = throw(ArgumentError("A union has no member $index places past its last."))

member(f::F, fs::UnionFilesystem, index::Int, arguments::Vararg{Any, N}) where {F, N} = select(f, members(fs), index, arguments...)

present(member::AbstractFilesystem, path::PlainPath) = ispath(lstat(member, path))

# What a member tells of `path`, as the record that a union keeps of whatever kind of status its members give
status(member::AbstractFilesystem, path::PlainPath) = PosixStat(lstat(member, path))

whiteout(path::P) where {P <: PlainPath} = joinpath(parent(path), P(WHITEOUT * basename(path)))

# Some of the members of a union, by index, in the order that they lie
struct Layers
    bits::UInt64
end

const MAX_MEMBERS = 8 * sizeof(UInt64)

Layers() = Layers(UInt64(0))
uppermost(count::Int) = Layers(~UInt64(0) >>> (MAX_MEMBERS - count))
with(layers::Layers, index::Int) = Layers(layers.bits | UInt64(1) << (index - 1))

Base.eltype(::Type{Layers}) = Int
Base.length(layers::Layers) = count_ones(layers.bits)
Base.isempty(layers::Layers) = iszero(layers.bits)
Base.in(index::Int, layers::Layers) = isodd(layers.bits >> (index - 1))
Base.iterate(layers::Layers, bits::UInt64 = layers.bits) = if !iszero(bits) trailing_zeros(bits) + 1, bits & (bits - 1) end

# Resolution

"""
    Reached{P}

Where a path leads within a union: the `path` itself, with no symbolic link
above its last component; the members `above` whose directories make up its
directory; the member that holds it, as the index `holder`, and its `lstat`
there, `st`, or zero and the `stat` of nothing where none does; and the
members `below` whose directories make it up, if it is one.
"""
struct Reached{P <: PlainPath}
    path::P
    above::Layers
    holder::Int
    st::PosixStat
    below::Layers
end

Reached(fs::UnionFilesystem, root::PlainPath) = Reached(root, Layers(), 1, member(status, fs, 1, root), uppermost(length(members(fs))))

# `name` within `dir`, among the members `above` that make that directory up, each of which is asked for it once
function Reached(fs::UnionFilesystem, above::Layers, dir::P, name::Union{String, SubString{String}}) where {P <: PlainPath}
    path = joinname(dir, name)
    holder, held, below = 0, absent(), Layers()
    for index in above
        marked = marks(fs, index)
        iszero(holder) && marked && startswith(name, WHITEOUT) && break
        st = member(status, fs, index, path)
        if !ispath(st)
            marked && member(present, fs, index, joinname(dir, WHITEOUT * name)) && break
            continue
        end
        iszero(holder) && ((holder, held) = (index, st))
        isdir(st) || break
        below = with(below, index)
        marked && member(present, fs, index, joinname(path, OPAQUE)) && break
    end
    Reached(path, above, holder, held, below)
end

"""
    canonical(fs::UnionFilesystem, path::P, follow::Bool) -> Reached{P}

Where `path` leads within `fs` through its symbolic links, the last
component's included if `follow`. Only the last component may not exist.
"""
function canonical(fs::UnionFilesystem, path::PlainPath, follow::Bool)
    from = root(path)
    isnothing(from) && throw(ArgumentError("Cannot resolve the relative path $path within a $(nameof(typeof(fs))). Use an absolute path."))
    canonical(fs, Reached(fs, from), path, follow, 0)
end

function canonical(fs::UnionFilesystem, from::Reached{P}, path::P, follow::Bool, hops::Int) where {P <: PlainPath}
    rooted = isabsolute(path)
    start = if rooted Reached(fs, something(root(path))) else from end
    canonical(fs, start, Iterators.drop(path, Int(rooted)), path, follow, hops)
end

# By the text of a link, in which a `..` is where it was written
function canonical(fs::UnionFilesystem, from::Reached{P}, text::String, follow::Bool, hops::Int) where {P <: PlainPath}
    top, names = steps(P, text)
    canonical(fs, if isnothing(top) from else Reached(fs, top) end, names, text, follow, hops)
end

function canonical(fs::UnionFilesystem, here::Reached{P}, names, path, follow::Bool, hops::Int) where {P <: PlainPath}
    hops > MAX_SYMLINK_HOPS && failed("resolve", path, Libc.ELOOP)
    coming = iterate(names)
    while !isnothing(coming)
        name, state = coming
        coming = iterate(names, state)
        name == pseudoself(P) && continue
        if name == pseudoparent(P)
            here = canonical(fs, something(parent(here.path), here.path), false)
            continue
        end
        next, last = Reached(fs, here.below, here.path, name), isnothing(coming)
        here = if iszero(next.holder)
            last || failed("resolve", path, Libc.ENOENT)
            next
        elseif islink(next.st) && (follow || !last)
            canonical(fs, here, member(linktext, fs, next.holder, next.path), true, hops + 1)
        elseif isdir(next.st) || last
            next
        else
            failed("resolve", path, Libc.ENOTDIR)
        end
    end
    here
end

# Where `path` leads within `fs`, which holds it
function locate(fs::UnionFilesystem, path::PlainPath, follow::Bool = true)
    reached = canonical(fs, path, follow)
    ispath(reached.st) || failed("resolve", path, Libc.ENOENT)
    reached
end

# Reading

# The `lstat` of what `path` leads to, which a member gave, or of nothing where no member holds it
function statpath(fs::UnionFilesystem, path::PlainPath, follow::Bool)
    orabsent(() -> canonical(fs, path, follow).st)
end

Base.stat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, true)
Base.lstat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, false)

function linktext(fs::UnionFilesystem, path::PlainPath)
    reached = locate(fs, path, false)
    member(linktext, fs, reached.holder, reached.path)
end

# The names in the directory `dir` of a member, each with the kind that the member's listing told for it, or zero
function listing(member::AbstractFilesystem, dir::PlainPath)
    found = children(member, dir)
    isnothing(found) && return Pair{String, UInt16}[]
    items = last(found)
    try
        Pair{String, UInt16}[named(item) for item in items]
    finally
        donewith(items)
    end
end

# What is within the directory `reached`, as the members that make it up give and take away: each name is of the first to have it
function merged(fs::UnionFilesystem, reached::Reached)
    kept, taken = Pair{String, UInt16}[], Set{String}()
    for index in reached.below
        listed, marked = member(listing, fs, index, reached.path), marks(fs, index)
        for (name, kind) in listed
            removal = marked && startswith(name, WHITEOUT)
            removal || name in taken || push!(kept, name => kind)
        end
        for (name, _) in listed
            push!(taken, if marked chopprefix(name, WHITEOUT) else name end)
        end
    end
    kept
end

# Directory entries

"""
    Listed{F, P} <: AbstractFileHandle

A directory of a union as it was when listed: where it was reached, and so
which members make it up. Its entries are looked for in those members alone,
by name. It is a handle to list from and no more: `handle` of a path in a
union gives a `PathHandle`.
"""
struct Listed{F <: UnionFilesystem, P <: PlainPath} <: AbstractFileHandle{F, Listed{F, P}}
    fs::F
    reached::Reached{P}
end

filesystem(listed::Listed) = listed.fs
Base.pathof(listed::Listed) = FilePath(listed.fs, listed.reached.path)

found(listed::Listed, name::PlainPath) = Reached(listed.fs, listed.reached.below, listed.reached.path, String(name))

Base.lstat(listed::Listed, name::PlainPath) = found(listed, name).st

function Base.stat(listed::Listed, name::PlainPath)
    reached = found(listed, name)
    if islink(reached.st) stat(listed.fs, reached.path) else reached.st end
end

# All else of a name in the directory is asked of the union, by the path of that name
located(listed::Listed, name::PlainPath) = listed.fs, joinname(listed.reached.path, String(name))

for f in (:handle, :(Base.open), :linktext, :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable), :(Base.mkdir), :(Base.touch), :(Base.rm), :removetree)
    @eval $f(listed::Listed, name::PlainPath; kwargs...) = $f(located(listed, name)...; kwargs...)
end

Base.symlink(target::String, listed::Listed, name::PlainPath) = symlink(target, located(listed, name)...)

for (f, arguments) in METADATA
    @eval $f(listed::Listed, name::PlainPath, $(arguments...)) = $f(located(listed, name)..., $(map(argument -> first(argument.args), arguments)...))
end

for f in (:(Base.rename), :(Base.hardlink))
    @eval $f(listed::Listed, name::PlainPath, tobase::Union{UnionFilesystem, Listed}, topath::PlainPath; kwargs...) =
        $f(located(listed, name)..., located(tobase, topath)...; kwargs...)
    @eval $f(fs::UnionFilesystem, path::PlainPath, listed::Listed, name::PlainPath; kwargs...) = $f(fs, path, located(listed, name)...; kwargs...)
end

function children(listed::Listed, name::PlainPath)
    reached = found(listed, name)
    islink(reached.st) && return children(listed.fs, reached.path)
    isdir(present(reached.st, reached.path)) || return
    Listed(listed.fs, reached) => merged(listed.fs, reached)
end

function children(fs::UnionFilesystem, path::PlainPath)
    reached = locate(fs, path)
    isdir(reached.st) || return
    Listed(fs, reached) => merged(fs, reached)
end

function Base.open(fs::UnionFilesystem, path::PlainPath; kwargs...)
    modifies(openoptions(; kwargs...)) && unsupported("open", fs, path)
    reached = locate(fs, path)
    member((held, at) -> open(held, at; kwargs...), fs, reached.holder, reached.path)
end

Base.close(fs::UnionFilesystem) = (map(close, members(fs)); nothing)
