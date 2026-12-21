"""
    CopyOnWriteFilesystem(base::AbstractFilesystem, delta::AbstractFilesystem) <: UnionFilesystem

The filesystem `base` as changed by `delta`, which receives every change and
leaves `base` as it was.

What is in `delta` is found before what is in `base`. A file of `base` is
copied to `delta` when first modified, and removing something of `base` records
its removal in `delta` (see [`UnionFilesystem`](@ref)). `delta` may itself be
read-only, as a layer of an image is over those beneath it.

Renaming a directory that has a part in `base` is refused as `EXDEV`, as it
would need the whole of it copied: `mv` does so.
"""
struct CopyOnWriteFilesystem{P <: PlainPath{Unhandleable}, B <: AbstractFilesystem, D <: AbstractFilesystem} <:
       UnionFilesystem{PathHandle{CopyOnWriteFilesystem{P, B, D}, P}}
    base::B
    delta::D
    CopyOnWriteFilesystem{P}(base::B, delta::D) where {P, B <: AbstractFilesystem, D <: AbstractFilesystem} = new{P, B, D}(base, delta)
end

CopyOnWriteFilesystem(base::AbstractFilesystem, delta::AbstractFilesystem) = CopyOnWriteFilesystem{PosixPath}(base, delta)

"""
    OverlayFilesystem(top::AbstractFilesystem, lowers::AbstractFilesystem...)

The `lowers` merged, as changed by `top`: a `CopyOnWriteFilesystem` over a
`MergedFilesystem`.
"""
const OverlayFilesystem{P, M, T} = CopyOnWriteFilesystem{P, MergedFilesystem{P, M}, T}

OverlayFilesystem(top::AbstractFilesystem, lowers::AbstractFilesystem...) = CopyOnWriteFilesystem(MergedFilesystem(lowers...), top)

const DELTA, BASE = 1, 2

members(fs::CopyOnWriteFilesystem) = (fs.delta, fs.base)
marks(::CopyOnWriteFilesystem, index::Int) = index == DELTA

Base.isreadonly(fs::CopyOnWriteFilesystem) = isreadonly(fs.delta)

# Bringing what a change needs into the delta

function raise(fs::CopyOnWriteFilesystem, dir::PlainPath)
    present(fs.delta, dir) && return
    isempty(canonical(fs, dir, false).below) && throw(SystemError(string(dir), Libc.ENOENT))
    raise(fs, parent(dir))
    mkdir(fs.delta, dir)
end

# Bring what was `reached`, which exists, into the delta
function copyup(fs::CopyOnWriteFilesystem, reached::Reached)
    (index, st), path = something(reached.found), reached.path
    index == DELTA && return
    raise(fs, parent(path))
    if islink(st)
        symlink(readlink(fs.base, path), fs.delta, path)
    elseif isdir(st)
        mkdir(fs.delta, path)
    else
        copyfile(fs.base, path, fs.delta, path)
    end
end

# Make way in the delta for a new entry at `path`, which does not exist: whether it had been removed
function vacant(fs::CopyOnWriteFilesystem, path::PlainPath)
    raise(fs, parent(path))
    removed = present(fs.delta, whiteout(path))
    removed && rm(fs.delta, whiteout(path))
    removed
end

beneath(fs::CopyOnWriteFilesystem, reached::Reached) = BASE in reached.above && present(fs.base, reached.path)

# Writing

function Base.open(fs::CopyOnWriteFilesystem, path::PlainPath; exclusive::Bool = false, kwargs...)
    opts, reached = openoptions(; kwargs...), canonical(fs, path, true)
    found = reached.found
    if !modifies(opts)
        isnothing(found) && throw(SystemError(string(path), Libc.ENOENT))
        return member((held, at) -> open(held, at; kwargs...), fs, first(found), reached.path)
    end
    if isnothing(found)
        opts.create || throw(SystemError(string(path), Libc.ENOENT))
        vacant(fs, reached.path)
    else
        exclusive && throw(SystemError(string(path), Libc.EEXIST))
        copyup(fs, reached)
    end
    open(fs.delta, reached.path; kwargs...)
end

function Base.mkdir(fs::CopyOnWriteFilesystem, path::P; kwargs...) where {P <: PlainPath}
    reached = canonical(fs, path, false)
    isnothing(reached.found) || throw(SystemError(string(path), Libc.EEXIST))
    removed = vacant(fs, reached.path)
    mkdir(fs.delta, reached.path; kwargs...)
    removed && touch(fs.delta, joinpath(reached.path, P(OPAQUE)))
    nothing
end

function Base.touch(fs::CopyOnWriteFilesystem, path::PlainPath)
    reached = canonical(fs, path, true)
    if isnothing(reached.found) vacant(fs, reached.path) else copyup(fs, reached) end
    touch(fs.delta, reached.path)
end

function Base.rm(fs::CopyOnWriteFilesystem, path::PlainPath; recursive::Bool = false)
    reached = locate(fs, path, false)
    resolved = reached.path
    isnothing(parent(resolved)) && throw(SystemError(string(path), Libc.EBUSY))
    recursive || isempty(mergednames(fs, reached)) || throw(SystemError(string(path), Libc.ENOTEMPTY))
    remains = beneath(fs, reached)
    present(fs.delta, resolved) && removetree(fs.delta, resolved)
    remains && (raise(fs, parent(resolved)); touch(fs.delta, whiteout(resolved)))
    nothing
end

function Base.rename(fs::CopyOnWriteFilesystem, path::PlainPath, tofs::CopyOnWriteFilesystem, topath::PlainPath; replace::Bool = true)
    fs === tofs || throw(SystemError("rename", Libc.EXDEV))
    from, to = locate(fs, path, false), canonical(fs, topath, false)
    (isnothing(parent(from.path)) || isnothing(parent(to.path))) && throw(SystemError("rename", Libc.EBUSY))
    replace || isnothing(to.found) || throw(SystemError(string(topath), Libc.EEXIST))
    remains = beneath(fs, from)
    isdir(last(something(from.found))) && remains && throw(SystemError("rename", Libc.EXDEV))
    copyup(fs, from)
    vacant(fs, to.path)
    Base.rename(fs.delta, from.path, fs.delta, to.path)
    remains && touch(fs.delta, whiteout(from.path))
    nothing
end

# Metadata

for (f, arguments) in METADATA
    @eval function $f(fs::CopyOnWriteFilesystem, path::PlainPath, $(arguments...))
        reached = locate(fs, path)
        copyup(fs, reached)
        $f(fs.delta, reached.path, $(map(argument -> first(argument.args), arguments)...))
    end
end

# Links

function Base.symlink(target::PlainPath, fs::CopyOnWriteFilesystem, path::PlainPath)
    reached = canonical(fs, path, false)
    isnothing(reached.found) || throw(SystemError(string(path), Libc.EEXIST))
    vacant(fs, reached.path)
    symlink(target, fs.delta, reached.path)
end

function Base.hardlink(fs::CopyOnWriteFilesystem, path::PlainPath, tofs::CopyOnWriteFilesystem, topath::PlainPath)
    fs === tofs || throw(SystemError("hardlink", Libc.EXDEV))
    from, to = locate(fs, path, false), canonical(fs, topath, false)
    isnothing(to.found) || throw(SystemError(string(topath), Libc.EEXIST))
    copyup(fs, from)
    vacant(fs, to.path)
    hardlink(fs.delta, from.path, fs.delta, to.path)
end
