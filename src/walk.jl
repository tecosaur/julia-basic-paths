# Walking a tree of directories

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
