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

whiteout(path::P) where {P <: PlainPath} = joinpath(parent(path), P(WHITEOUT * basename(path)))

hidden(fs::UnionFilesystem, index::Int, path::PlainPath) = marks(fs, index) && member(present, fs, index, whiteout(path))

# Resolution

"""
    Reached{P}

Where a path leads within a union: the `path` itself, with no symbolic link
above its last component; the members `above` whose directories make up its
directory; the member that holds it and its `lstat` there, as `found`, or
`nothing`; and the members `below` whose directories make it up, if it is one.
Members are given by index.
"""
struct Reached{P <: PlainPath}
    path::P
    above::Vector{Int}
    found::Union{Nothing, Tuple{Int, Base.Filesystem.StatStruct}}
    below::Vector{Int}
end

Reached(fs::UnionFilesystem, root::PlainPath) = Reached(root, Int[], (1, member(lstat, fs, 1, root)), collect(1:length(members(fs))))

# `path` among the members `above` that make up its directory, each of which is asked for it once
function Reached(fs::UnionFilesystem, above::Vector{Int}, path::P) where {P <: PlainPath}
    found, below = nothing, Int[]
    for index in above
        isnothing(found) && marks(fs, index) && startswith(basename(path), WHITEOUT) && break
        st = member(lstat, fs, index, path)
        if !ispath(st)
            hidden(fs, index, path) && break
            continue
        end
        found = @something found (index, st)
        isdir(st) || break
        push!(below, index)
        marks(fs, index) && member(present, fs, index, joinpath(path, P(OPAQUE))) && break
    end
    Reached(path, above, found, below)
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
    hops > MAX_SYMLINK_HOPS && throw(SystemError(string(path), Libc.ELOOP))
    here, names = if isabsolute(path) Reached(fs, something(root(path))) else from end, components(path)
    for (place, name) in enumerate(names)
        if name == pseudoparent(P)
            here = canonical(fs, something(parent(here.path), here.path), false)
            continue
        end
        next, final = Reached(fs, here.below, joinpath(here.path, P(name))), place == length(names)
        here = if isnothing(next.found)
            final || throw(SystemError(string(path), Libc.ENOENT))
            next
        elseif islink(next.found[2]) && (follow || !final)
            canonical(fs, here, convert(P, member(readlink, fs, next.found[1], next.path)), true, hops + 1)
        elseif isdir(next.found[2]) || final
            next
        else
            throw(SystemError(string(path), Libc.ENOTDIR))
        end
    end
    here
end

# Where `path` leads within `fs`, which holds it
function locate(fs::UnionFilesystem, path::PlainPath, follow::Bool = true)
    reached = canonical(fs, path, follow)
    isnothing(reached.found) && throw(SystemError(string(path), Libc.ENOENT))
    reached
end

# Reading

# The `lstat` of what `path` leads to, which a member gave, or of nothing where no member holds it
function statpath(fs::UnionFilesystem, path::PlainPath, follow::Bool)
    orabsent(string(path)) do
        found = canonical(fs, path, follow).found
        if isnothing(found) absent(string(path)) else last(found) end
    end
end

Base.stat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, true)
Base.lstat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, false)

function Base.readlink(fs::UnionFilesystem, path::PlainPath)
    reached = locate(fs, path, false)
    member(readlink, fs, first(something(reached.found)), reached.path)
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
    isdir(last(something(reached.found))) || return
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
    @something entry.reached (entry.reached = Reached(entry.fs, entry.dir.below, joinpath(entry.dir.path, P(entry.name))))

function Base.lstat(entry::UnionEntry)
    found = reached(entry).found
    if isnothing(found) absent(entry.name) else last(found) end
end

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
    member((held, at) -> open(held, at; kwargs...), fs, first(something(reached.found)), reached.path)
end

Base.close(fs::UnionFilesystem) = (map(close, members(fs)); nothing)
