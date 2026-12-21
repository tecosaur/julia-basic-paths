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
    layers(fs::UnionFilesystem, dir::P) -> Vector{Int}

The indices of the members of `fs` whose directories make up the directory
`dir`, a path with no symbolic link in it.
"""
function layers(fs::UnionFilesystem, dir::P) where {P <: PlainPath}
    above, found = parent(dir), Int[]
    isnothing(above) && return collect(1:length(members(fs)))
    for index in layers(fs, above)
        st = member(lstat, fs, index, dir)
        if !ispath(st)
            hidden(fs, index, dir) && break
        else
            isdir(st) || break
            push!(found, index)
            marks(fs, index) && member(present, fs, index, joinpath(dir, P(OPAQUE))) && break
        end
    end
    found
end

# The index of the member that holds `path`, which has no symbolic link above its last component, and its `lstat` there
function entry(fs::UnionFilesystem, path::PlainPath)
    above = parent(path)
    isnothing(above) && return 1, member(lstat, fs, 1, path)
    for index in layers(fs, above)
        marks(fs, index) && startswith(basename(path), WHITEOUT) && return
        st = member(lstat, fs, index, path)
        ispath(st) && return index, st
        hidden(fs, index, path) && return
    end
end

"""
    canonical(fs::UnionFilesystem, path::P, follow::Bool) -> P

The path within `fs` that `path` leads to through its symbolic links, the last
component's included if `follow`. Only the last component may not exist.
"""
function canonical(fs::UnionFilesystem, path::PlainPath, follow::Bool)
    from = root(path)
    isnothing(from) && throw(ArgumentError("Cannot resolve the relative path $path within a $(nameof(typeof(fs))). Use an absolute path."))
    canonical(fs, from, path, follow, 0)
end

function canonical(fs::UnionFilesystem, from::P, path::P, follow::Bool, hops::Int) where {P <: PlainPath}
    hops > MAX_SYMLINK_HOPS && throw(SystemError(string(path), Libc.ELOOP))
    current::P, names = something(root(path), from), components(path)
    for (place, name) in enumerate(names)
        if name == pseudoparent(P)
            current = something(parent(current), current)
            continue
        end
        candidate, final = joinpath(current, P(name)), place == length(names)
        found = entry(fs, candidate)
        current = if isnothing(found)
            final || throw(SystemError(string(path), Libc.ENOENT))
            candidate
        elseif islink(found[2]) && (follow || !final)
            canonical(fs, current, convert(P, member(readlink, fs, found[1], candidate)), true, hops + 1)
        elseif isdir(found[2]) || final
            candidate
        else
            throw(SystemError(string(path), Libc.ENOTDIR))
        end
    end
    current
end

# The index of the member that holds what `path` leads to, the path it has there, and its `lstat`
function locate(fs::UnionFilesystem, path::PlainPath, follow::Bool = true)
    resolved = canonical(fs, path, follow)
    found = entry(fs, resolved)
    isnothing(found) && throw(SystemError(string(path), Libc.ENOENT))
    found[1], resolved, found[2]
end

# Reading

# The `lstat` of what `path` leads to, which a member gave, or of nothing where no member holds it
function statpath(fs::UnionFilesystem, path::PlainPath, follow::Bool)
    orabsent(string(path)) do
        found = entry(fs, canonical(fs, path, follow))
        if isnothing(found) absent(string(path)) else last(found) end
    end
end

Base.stat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, true)
Base.lstat(fs::UnionFilesystem, path::PlainPath) = statpath(fs, path, false)

function Base.readlink(fs::UnionFilesystem, path::PlainPath)
    index, resolved = locate(fs, path, false)
    member(readlink, fs, index, resolved)
end

function children(fs::UnionFilesystem, path::P) where {P <: PlainPath}
    _, dir, st = locate(fs, path)
    isdir(st) || return
    names, gone = String[], Set{String}()
    for index in layers(fs, dir)
        listed = member(listing, fs, index, dir)
        removals = if marks(fs, index) filter(startswith(WHITEOUT), listed) else String[] end
        append!(names, name for name in setdiff(listed, removals) if name ∉ gone && name ∉ names)
        union!(gone, (chopprefix(removal, WHITEOUT) for removal in removals))
    end
    [FilePath(fs, joinpath(dir, P(name))) for name in names]
end

listing(member::AbstractFilesystem, dir::PlainPath) = entrynames(children(member, dir))

function Base.open(fs::UnionFilesystem, path::PlainPath; kwargs...)
    modifies(openoptions(; kwargs...)) && unsupported("open", fs, path)
    index, resolved = locate(fs, path)
    member((held, at) -> open(held, at; kwargs...), fs, index, resolved)
end

Base.close(fs::UnionFilesystem) = (map(close, members(fs)); nothing)
