"""
    UnionFilesystem{H} <: AbstractFilesystem{H}

Abstract type for a filesystem made of others laid over one another, the
`members(fs)`, the first uppermost. A name is found in the first member that has
it, and a directory is all the directories of that name, down to the first
member that has something else there.

Symbolic links are followed within the union, not within the member that holds
them, so a union resolves each path itself, one component at a time. Its handles
are `PathHandle`s.

Where `marks(fs, member)`, the names in `member` that begin `.wh.` are not
entries but record removals, as in a container image layer: `.wh.<name>` hides
`<name>` in the members beneath, and `.wh..wh..opq` hides all that is beneath its
directory.
"""
abstract type UnionFilesystem{H} <: AbstractFilesystem{H} end

const WHITEOUT = ".wh."
const OPAQUE = ".wh..wh..opq"

marks(::UnionFilesystem, member::AbstractFilesystem) = false

present(member::AbstractFilesystem, path::PlainPath) = ispath(lstat(member, path))

whiteout(path::P) where {P <: PlainPath} = joinpath(parent(path), P(WHITEOUT * basename(path)))

hidden(fs::UnionFilesystem, member::AbstractFilesystem, path::PlainPath) = marks(fs, member) && present(member, whiteout(path))

# Resolution

"""
    layers(fs::UnionFilesystem, dir::P) -> Vector

The members of `fs` whose directories make up the directory `dir`, a path with
no symbolic link in it.
"""
function layers(fs::UnionFilesystem, dir::P) where {P <: PlainPath}
    above, found = parent(dir), AbstractFilesystem[]
    isnothing(above) && return AbstractFilesystem[members(fs)...]
    for member in layers(fs, above)
        st = lstat(member, dir)
        if !ispath(st)
            hidden(fs, member, dir) && break
        else
            isdir(st) || break
            push!(found, member)
            marks(fs, member) && present(member, joinpath(dir, P(OPAQUE))) && break
        end
    end
    found
end

# The member that holds `path`, which has no symbolic link above its last component, and its `lstat` there
function entry(fs::UnionFilesystem, path::PlainPath)
    above = parent(path)
    isnothing(above) && return first(members(fs)), lstat(first(members(fs)), path)
    for member in layers(fs, above)
        marks(fs, member) && startswith(basename(path), WHITEOUT) && return
        st = lstat(member, path)
        ispath(st) && return member, st
        hidden(fs, member, path) && return
    end
end

"""
    canonical(fs::UnionFilesystem, path::P, follow::Bool) -> P

The path within `fs` that `path` leads to through its symbolic links, the last
component's included if `follow`. Only the last component may not exist.
"""
canonical(fs::UnionFilesystem, path::PlainPath, follow::Bool) = canonical(fs, root(path), path, follow, 0)

function canonical(fs::UnionFilesystem, from::Union{P, Nothing}, path::P, follow::Bool, hops::Int) where {P <: PlainPath}
    isnothing(from) && throw(ArgumentError("Cannot resolve the relative path $path within a $(nameof(typeof(fs))). Use an absolute path."))
    hops > MAX_SYMLINK_HOPS && throw(SystemError(string(path), Libc.ELOOP))
    current, names = if isabsolute(path) root(path) else from end, components(path)
    for (index, name) in enumerate(names)
        if name == pseudoparent(P)
            current = something(parent(current), current)
            continue
        end
        candidate, final = joinpath(current, P(name)), index == length(names)
        found = entry(fs, candidate)
        current = if isnothing(found)
            final || throw(SystemError(string(path), Libc.ENOENT))
            candidate
        elseif islink(found[2]) && (follow || !final)
            canonical(fs, current, P(readlink(found[1], candidate)), true, hops + 1)
        elseif isdir(found[2]) || final
            candidate
        else
            throw(SystemError(string(path), Libc.ENOTDIR))
        end
    end
    current
end

# The member that holds what `path` leads to, the path it has there, and its `lstat`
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
    member, resolved = locate(fs, path, false)
    readlink(member, resolved)
end

function children(fs::UnionFilesystem, path::P) where {P <: PlainPath}
    _, dir, st = locate(fs, path)
    isdir(st) || return
    names, gone = String[], Set{String}()
    for member in layers(fs, dir)
        listed = [String(basename(child)) for child in children(member, dir)]
        removals = if marks(fs, member) filter(startswith(WHITEOUT), listed) else String[] end
        append!(names, name for name in setdiff(listed, removals) if name ∉ gone && name ∉ names)
        union!(gone, (chopprefix(removal, WHITEOUT) for removal in removals))
    end
    [FilePath(fs, joinpath(dir, P(name))) for name in names]
end

function Base.open(fs::UnionFilesystem, path::PlainPath; kwargs...)
    modifies(openoptions(; kwargs...)) && unsupported("open", fs, path)
    member, resolved = locate(fs, path)
    open(member, resolved; kwargs...)
end

Base.close(fs::UnionFilesystem) = foreach(close, members(fs))
