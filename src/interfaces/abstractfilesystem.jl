"""
    AbstractFilesystem{H}

Abstract type for filesystems, each of which names the type `H` of the handles
it resolves paths to.

A filesystem and its handle type refer to each other, and so must be declared
together in a `typegroup`:

```julia
typegroup
    struct MyFilesystem <: AbstractFilesystem{MyHandle} end
    struct MyHandle <: AbstractFileHandle{MyFilesystem, MyHandle}
        # ...
    end
end
```

Paths within a filesystem are [`FilePath`](@ref)s; a filesystem does not define
a path type of its own.
"""
abstract type AbstractFilesystem{H} end # `H` cannot be bounded: a `typegroup` has not resolved it yet (`FilePath` checks it)

"""
    AbstractFileHandle{F<:AbstractFilesystem} <: AbstractHandle

Abstract type for file handles associated with a specific filesystem.

An `AbstractFileHandle{F}` represent an authoritative reference to a resource on
the filesystem `F`.

# Extended help

## AbstractFilesystem Interface

A filesystem implements two families of methods, and everything else is derived
from them.

The first acts on a `base` and a pure `path` beneath it, where `base` is either
the filesystem itself (resolving `path` as the filesystem would, from its root)
or a handle to a directory within it (resolving the relative `path` from there):

```julia
handle(base, path; read, write) :: AbstractFileHandle
stat(base, path)                :: StatStruct
lstat(base, path)               :: StatStruct # of a symbolic link, not its target
open(base, path; lock, read, write, create, truncate, append) :: IO
children(base, path)            :: Union{Nothing, iterator of AbstractResolvable{<:AbstractFileHandle}}
```

The second acts on a handle itself:

```julia
stat(::AbstractFileHandle)     :: StatStruct
open(::AbstractFileHandle; lock, read, write, truncate, append) :: IO
children(::AbstractFileHandle) :: Union{Nothing, iterator of AbstractResolvable{<:AbstractFileHandle}}
isopen(::AbstractFileHandle)   :: Bool
close(::AbstractFileHandle)
```

From these, a [`FilePath`](@ref) (a filesystem and a path) and a
[`RelativePath`](@ref) (a handle and a path) gain `handle`, `stat`, `lstat`,
`open`, `children`, `read` and `write`, each calling the first family once
without resolving an intermediate handle. A handle gains `read`, and the
predicates and accessors that are derived from `stat`:

```julia
ispath, isdir, isfile, islink, isfifo, issocket, ischardev, isblockdev,
filemode, filesize, mtime, ctime, uperm, gperm, operm,
issetuid, issetgid, issticky
```

### Writeable filesystem

A filesystem that can be modified additionally implements, on a `base` and a
`path`:

```julia
mkdir(base, path; mode)
touch(base, path)
rm(base, path; recursive)
rename(base, path, tobase, topath)
symlink(target, base, path)
hardlink(base, path, tobase, topath)
```

A [`FilePath`](@ref) and a [`RelativePath`](@ref) gain the corresponding methods
from these. Those a filesystem does not implement throw a `SystemError`:
`EROFS` for `mkdir`, `touch`, `rm` and `rename`, and `EOPNOTSUPP` for `symlink` and
`hardlink`.
"""
abstract type AbstractFileHandle{F<:AbstractFilesystem, H} <: AbstractHandle{H} end

# API generics

isabsolute(::AbstractFileHandle) = true

for f in (:ispath,
          :isdir,
          :isfile,
          :isfifo,
          :ischardev,
          :isblockdev,
          :issocket,
          :issetuid,
          :issetgid,
          :issticky,
          :uperm,
          :gperm,
          :operm,
          :filemode,
          :filesize,
          :mtime,
          :ctime)
    @eval (Base.$f)(path::AbstractFileHandle)  = ($f)(stat(path))
end

# Generic fallbacks

Base.lstat(h::AbstractFileHandle) = stat(h)
Base.islink(h::AbstractFileHandle) = islink(lstat(h))

Base.read(hdl::AbstractFileHandle) = open(read, hdl)
Base.read(hdl::AbstractFileHandle, ::Type{T}) where {T} = open(io -> read(io, T), hdl)

# Mutation defaults

const FilesystemBase = Union{AbstractFilesystem, AbstractFileHandle}

for f in (:mkdir, :touch, :rm)
    @eval Base.$f(::FilesystemBase, path::AbstractPath; kwargs...) = throw(SystemError($(string(f)), Libc.EROFS, string(path)))
end

Base.rename(::FilesystemBase, path::AbstractPath, ::FilesystemBase, ::AbstractPath) =
    throw(SystemError("rename", Libc.EROFS, string(path)))
Base.symlink(::AbstractString, ::FilesystemBase, path::AbstractPath) =
    throw(SystemError("symlink", Libc.EOPNOTSUPP, string(path)))
Base.hardlink(::FilesystemBase, path::AbstractPath, ::FilesystemBase, ::AbstractPath) =
    throw(SystemError("hardlink", Libc.EOPNOTSUPP, string(path)))

"""
    children(path::Path) -> Union{Nothing, iterator of Path}

The entries of the directory that `path` resolves to, or `nothing` if it does
not resolve to a directory.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function children end

# Path standard type

"""
    Path (alias for AbstractResolvable{<:AbstractFileHandle})

Abstract type for paths that can be resolved to file handles.
"""
const Path = AbstractResolvable{<:AbstractFileHandle}

# Path: mapreduce

struct MapReducer{BF, LF, MF, RF, DF}
    branchfn::BF
    leaffn::LF
    mergefn::MF
    reducefn::RF
    descendif::DF
    followlinks::Bool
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

# REVIEW: thread a per-directory context (branchfn's value) down to leaffn/descendif, for paths, depth, and inherited rules
function (m::MapReducer)(node, entries)
    isnothing(entries) && return m.leaffn(node)
    value(entry) = if (m.followlinks || !islink(entry)) && isdir(entry) && m.descendif(entry)
        m(entry)
    else
        m.leaffn(entry)
    end
    m.mergefn(m.branchfn(node), m.reducefn(Iterators.map(value, entries)))
end

"""
    mapreducepath(branchfn::Function, leaffn::Function, mergefn::Function, reducefn::Function, path::Path; [descendif::Function, followlinks::Bool])
    mapreducepath([branchfn::Function = leaffn], leaffn::Function, reduceop::Function, path::Path; [descendif::Function, followlinks::Bool])

Traverse a filesystem, accumulating mapped values.

The `branchfn -> B` transformation is applied to each node whose children are
enumerated (a branch, even if it turns out to have no children), and the
`leaffn -> L` transformation is applied to every other node (a leaf). The
results are then reduced with either `reduceop`, folding the children's values
onto the branch value (`reduce(reduceop, L..., init = B)`), or
`mergefn(B, reducefn(L...))`, where `reducefn` must handle an empty iterator.

The traversal is a complete fold of the tree: it cannot stop early, visits
entries in no particular order (so `reducefn`/`reduceop` should be
associative), and does not expose depth. Entries are only guaranteed valid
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
mapreducepath(branchfn::FB, leaffn::FL, mergefn::FM, reducefn::FR, path::Path; descendif::FD = Returns(true), followlinks::Bool = false) where {FB <: Function, FL <: Function, FM <: Function, FR <: Function, FD <: Function} =
    MapReducer(branchfn, leaffn, mergefn, reducefn, descendif, followlinks)(path)

mapreducepath(branchfn::FB, leaffn::FL, op::FO, path::Path; descendif::FD = Returns(true), followlinks::Bool = false) where {FB <: Function, FL <: Function, FO <: Function, FD <: Function} =
    mapreducepath(branchfn, leaffn, SeededFold(op), identity, path; descendif, followlinks)

mapreducepath(nodefn::FN, op::FO, path::Path; descendif::FD = Returns(true), followlinks::Bool = false) where {FN <: Function, FO <: Function, FD <: Function} =
    mapreducepath(nodefn, nodefn, op, path; descendif, followlinks)
