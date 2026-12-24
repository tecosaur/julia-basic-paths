# What is in a directory: its entries, listing them, and walking a tree of them

"""
    Entry{H, D} <: AbstractResolvable{H}
    Entry(dir::AbstractFileHandle, at::Path, name::AbstractString, [kind::Integer = 0])

An entry of a directory: its `name` there, and the `kind` that the listing told
for it, as the type bits of a mode (`S_IFDIR` and the like), or zero where it
told none.

`dir` is a handle to the directory and `at` its path, absolute or from the
handle that the listing began from. An entry is reached through `dir` and its
name for as long as that handle is open, as it is until the listing has been
read to its end, and by its path, `at` and its name, after.

`parent(entry)` is `at`, and `joinpath(entry)` the entry's own path.
"""
struct Entry{H <: AbstractFileHandle, D <: ActualPath} <: AbstractResolvable{H}
    dir::H
    at::D
    name::String
    kind::UInt16
end

# An item of a listing is a name, or a name and the kind that was told for it
named(name::AbstractString) = String(name) => 0x0000
named(item::Pair) = item

Entry(dir::AbstractFileHandle, at::ActualPath, item::Union{AbstractString, Pair}) = Entry(dir, at, named(item)...)

# An entry is reached from the handle of its directory while that is open, and by its path after
@inline function withbase(f::F, entry::Entry, arguments::Vararg{Any, N}; kwargs...) where {F, N}
    isopen(entry.dir) && return f(entry.dir, segment(pathtype(entry.at), entry.name), arguments...; kwargs...)
    withbase(f, joinname(entry.at, entry.name), arguments...; kwargs...)
end

filesystem(entry::Entry) = filesystem(entry.dir)
Base.basename(entry::Entry) = entry.name
Base.parent(entry::Entry) = entry.at
Base.joinpath(entry::Entry, rest::PlainPath{Unbound}...) = joinpath(joinname(entry.at, entry.name), rest...)

Base.show(io::IO, entry::Entry) = print(io, "Entry(", repr(entry.name), ')')

# The listing told what an entry is, unless it is a link, which is whatever it leads to
Base.stat(entry::Entry) = if entry.kind in (0x0000, S_IFLNK) withbase(stat, entry) else lstat(entry) end
Base.islink(entry::Entry) = if iszero(entry.kind) islink(lstat(entry)) else entry.kind == S_IFLNK end

for (f, kind) in KINDS
    f == :islink || @eval function Base.$f(entry::Entry)
        entry.kind in (0x0000, S_IFLNK) && return $f(stat(entry))
        entry.kind == $kind
    end
end

# Listings

# The path of what a handle is of, from that handle
self(hdl::AbstractFileHandle) = RelativePath(hdl, pathtype(hdl)(pseudoself(pathtype(hdl))))

# What a filesystem's `children` gave, a handle to a directory and the items in it, as the entries of the directory `at`
struct Listing{H <: AbstractFileHandle, D <: ActualPath, I}
    dir::H
    at::D
    items::I
end

entries(::Nothing, ::ActualPath) = nothing
entries((dir, items)::Pair, at::ActualPath) = Listing(dir, at, items)

Base.IteratorSize(::Type{<:Listing}) = Base.SizeUnknown()
Base.eltype(::Type{Listing{H, D, I}}) where {H, D, I} = Entry{H, D}

function Base.iterate(listing::Listing, state...)
    next = iterate(listing.items, state...)
    isnothing(next) && return
    Entry(listing.dir, listing.at, first(next)), last(next)
end

Base.isopen(listing::Listing) = isopen(listing.dir)
donewith(listing::Listing) = donewith(listing.items)

children(path::ActualPath) = entries(withbase(children, path), withbase(directory, path))
children(hdl::AbstractFileHandle) = children(self(hdl))
children(entry::Entry) = entries(withbase(children, entry), joinname(entry.at, entry.name))

# Walking a tree

struct MapReducer{BF, LF, MF, RF, IF}
    branchfn::BF
    leaffn::LF
    mergefn::MF
    reducefn::RF
    ignore::IF
    followlinks::Bool
    within::Vector{NTuple{2, UInt}} # the directories being walked, by device and inode: kept only to follow links
end

# `(b, vs) -> reduce(op, vs; init = b)` boxes its kwargs and generator and defeats inference in the recursion
struct SeededFold{O} <: Function
    op::O
end

function (fold::SeededFold)(seed, values)
    for value in values
        seed = fold.op(seed, value)
    end
    seed
end

(m::MapReducer)(node) = m(node, children(node))

function (m::MapReducer)(node, entries)
    isnothing(entries) && return m.leaffn(node)
    value(entry) = if (m.followlinks || !islink(entry)) && isdir(entry) entered(m, entry) else m.leaffn(entry) end
    m.mergefn(m.branchfn(node), m.reducefn(Iterators.map(value, Iterators.filter(!m.ignore, entries))))
end

# What tells the directory `dir` from the others being walked, where its filesystem can
walked(dir) = @something fileid(stat(dir)) (UInt(0), UInt(0))

# A link is followed only to a directory that it is not within, or the walk would never end
function entered(m::MapReducer, dir)
    m.followlinks || return m(dir)
    id = walked(dir)
    islink(dir) && id in m.within && return m.leaffn(dir)
    push!(m.within, id)
    value = m(dir)
    pop!(m.within)
    value
end

"""
    mapreducepath(branchfn::Function, leaffn::Function, mergefn::Function, reducefn::Function, path::Path; [ignore::Function, followlinks::Bool])
    mapreducepath([branchfn::Function = leaffn], leaffn::Function, reduceop::Function, path::Path; [ignore::Function, followlinks::Bool])

Traverse a filesystem, accumulating mapped values.

The `branchfn -> B` transformation is applied to each node whose children are
enumerated (a branch, even if it turns out to have no children), and the
`leaffn -> L` transformation is applied to every other node (a leaf). The
results are then reduced with either `reduceop`, folding the children's values
onto the branch value (`reduce(reduceop, L..., init = B)`), or
`mergefn(B, reducefn(L...))`, where `reducefn` must handle an empty iterator.

An entry for which `ignore` is true is left out altogether: it is passed to
neither function, and is not entered if it is a directory. Symbolic links to
directories are leaves unless `followlinks` is set, and even then a link to a
directory that it is within is a leaf, so that the traversal ends.

The traversal is a complete fold of the tree: it cannot stop early, visits
entries in no particular order (so `reducefn`/`reduceop` should be associative
and commutative), and does not expose depth. Entries are only guaranteed valid
within the calls made for the directory that contains them; resolve anything
you want to keep (such as a path or `stat`) inside `leaffn`. If `reduceop` is
used, it should be a binary function that combines two values
(`reduceop(::L, ::L)`). If `reducefn` is used, it is supplied a single-pass
iterator of leaf values.

When using `reduceop`, it is possible to omit `branchfn` for convenience, in
which case `leaffn` is used for both branches and leaves.

# Examples

Count the total number of locations one may reach from a path:

```julia
numdest(path) = mapreducepath(_ -> 1, +, path)
```

Count only the number of directories entered under a path:

```julia
numdirs(path) = mapreducepath(_ -> 1, _ -> 0, +, path)
```

List the names of all leaves under a path, accumulating into one vector per
directory:

```julia
leafnames(path) = mapreducepath(_ -> String[], p -> [String(basename(p))], (_, names) -> names,
                                names -> reduce(append!, names; init = String[]), path)
```

Find the most steps one could take starting from a path:

```
maxdepth(path) = mapreducepath(_ -> nothing, _ -> 1, (_, dmax) -> dmax + 1, depths -> maximum(depths, init=0), path)
```
"""
function mapreducepath(branchfn::FB, leaffn::FL, mergefn::FM, reducefn::FR, path::Path;
                       ignore::FI = Returns(false), followlinks::Bool = false) where {
                           FB <: Function, FL <: Function, FM <: Function, FR <: Function, FI <: Function}
    within = NTuple{2, UInt}[]
    followlinks && push!(within, walked(path))
    MapReducer(branchfn, leaffn, mergefn, reducefn, ignore, followlinks, within)(path)
end

mapreducepath(branchfn::FB, leaffn::FL, op::FO, path::Path; ignore::FI = Returns(false),
              followlinks::Bool = false) where {FB <: Function, FL <: Function, FO <: Function, FI <: Function} =
    mapreducepath(branchfn, leaffn, SeededFold(op), identity, path; ignore, followlinks)

mapreducepath(nodefn::FN, op::FO, path::Path; ignore::FI = Returns(false), followlinks::Bool = false) where {FN <: Function, FO <: Function, FI <: Function} =
    mapreducepath(nodefn, nodefn, op, path; ignore, followlinks)
