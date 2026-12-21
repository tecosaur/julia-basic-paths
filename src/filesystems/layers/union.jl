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
status(member::AbstractFilesystem, path::PlainPath) = posixstat(lstat(member, path), String(path))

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
    st::Base.Filesystem.StatStruct
    below::Layers
end

Reached(fs::UnionFilesystem, root::PlainPath) = Reached(root, Layers(), 1, member(status, fs, 1, root), uppermost(length(members(fs))))

# `name` within `dir`, among the members `above` that make that directory up, each of which is asked for it once
function Reached(fs::UnionFilesystem, above::Layers, dir::P, name::Union{String, SubString{String}}) where {P <: PlainPath}
    path = joinname(dir, name)
    holder, held, below = 0, absent(String(path)), Layers()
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
    hops > MAX_SYMLINK_HOPS && failed("resolve", path, Libc.ELOOP)
    here, rooted, count = if isabsolute(path) Reached(fs, something(root(path))) else from end, isabsolute(path), length(path)
    for (place, name) in enumerate(path)
        (rooted && isone(place) || name == pseudoself(P)) && continue
        if name == pseudoparent(P)
            here = canonical(fs, something(parent(here.path), here.path), false)
            continue
        end
        next, final = Reached(fs, here.below, here.path, name), place == count
        here = if iszero(next.holder)
            final || failed("resolve", path, Libc.ENOENT)
            next
        elseif islink(next.st) && (follow || !final)
            canonical(fs, here, convert(P, member(readlink, fs, next.holder, next.path)), true, hops + 1)
        elseif isdir(next.st) || final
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
    orabsent(() -> canonical(fs, path, follow).st, String(path))
end

Base.stat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, true)
Base.lstat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, false)

function Base.readlink(fs::UnionFilesystem, path::PlainPath)
    reached = locate(fs, path, false)
    member(readlink, fs, reached.holder, reached.path)
end

# The names within the directory `reached`, as the members that make it up give them and take them away
function mergednames(fs::UnionFilesystem, reached::Reached)
    kept, taken = String[], Set{String}()
    for index in reached.below
        listed, marked = member(listing, fs, index, reached.path), marks(fs, index)
        for name in listed
            removal = marked && startswith(name, WHITEOUT)
            removal || name in taken || push!(kept, name)
        end
        for name in listed
            push!(taken, if marked chopprefix(name, WHITEOUT) else name end)
        end
    end
    kept
end

function children(fs::UnionFilesystem, path::PlainPath)
    reached = locate(fs, path)
    isdir(reached.st) || return
    entries(fs, reached)
end

entries(fs::UnionFilesystem, dir::Reached) = [UnionEntry(fs, dir, name) for name in mergednames(fs, dir)]

# Directory entries

"""
    UnionEntry

An entry of a directory of a union. It keeps where its directory was reached,
and so is looked for only in the members that make that directory up. What it
is found to be is kept from when it is first asked.
"""
mutable struct UnionEntry{F <: UnionFilesystem, P <: PlainPath, H <: AbstractFileHandle} <: AbstractResolvable{H}
    const fs::F
    const dir::Reached{P}
    const name::String
    reached::Union{Nothing, Reached{P}}
    UnionEntry(fs::F, dir::Reached{P}, name::String) where {H, F <: UnionFilesystem{H}, P} = new{F, P, H}(fs, dir, name, nothing)
end

filesystem(entry::UnionEntry) = entry.fs
Base.basename(entry::UnionEntry) = entry.name
Base.parent(entry::UnionEntry) = FilePath(entry.fs, entry.dir.path)
Base.joinpath(entry::UnionEntry, rest::PlainPath{Unhandleable}...) = joinpath(FilePath(entry.fs, reached(entry).path), rest...)

Base.show(io::IO, entry::UnionEntry) = print(io, "UnionEntry(", repr(joinpath(entry)), ')')

reached(entry::UnionEntry{F, P}) where {F, P} =
    @something entry.reached (entry.reached = Reached(entry.fs, entry.dir.below, entry.dir.path, entry.name))

Base.lstat(entry::UnionEntry) = reached(entry).st

function Base.stat(entry::UnionEntry)
    st = lstat(entry)
    if islink(st) stat(entry.fs, reached(entry).path) else st end
end

Base.islink(entry::UnionEntry) = islink(lstat(entry))

for f in (:ispath, :isdir, :isfile, :isfifo, :issocket, :ischardev, :isblockdev)
    @eval Base.$f(entry::UnionEntry) = $f(stat(entry))
end

for f in (:filemode, :filesize, :mtime, :ctime)
    @eval Base.$f(entry::UnionEntry) = $f(present(stat(entry)))
end

for f in (:handle, :(Base.open), :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable))
    @eval $f(entry::UnionEntry; kwargs...) = $f(entry.fs, reached(entry).path; kwargs...)
end

function children(entry::UnionEntry)
    here = reached(entry)
    st = lstat(entry)
    islink(st) && return children(entry.fs, here.path)
    isdir(present(st)) || return
    entries(entry.fs, here)
end

listing(member::AbstractFilesystem, dir::PlainPath) = entrynames(children(member, dir))

function Base.open(fs::UnionFilesystem, path::PlainPath; kwargs...)
    modifies(openoptions(; kwargs...)) && unsupported("open", fs, path)
    reached = locate(fs, path)
    member((held, at) -> open(held, at; kwargs...), fs, reached.holder, reached.path)
end

Base.close(fs::UnionFilesystem) = (map(close, members(fs)); nothing)
