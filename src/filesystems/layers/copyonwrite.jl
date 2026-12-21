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
    isempty(layers(fs, dir)) && throw(SystemError(string(dir), Libc.ENOENT))
    raise(fs, parent(dir))
    mkdir(fs.delta, dir)
end

function copyup(fs::CopyOnWriteFilesystem, path::PlainPath)
    index, st = something(entry(fs, path))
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

beneath(fs::CopyOnWriteFilesystem, path::PlainPath) = BASE in layers(fs, parent(path)) && present(fs.base, path)

# Writing

function Base.open(fs::CopyOnWriteFilesystem, path::PlainPath; exclusive::Bool = false, kwargs...)
    opts, resolved = openoptions(; kwargs...), canonical(fs, path, true)
    found = entry(fs, resolved)
    if !modifies(opts)
        isnothing(found) && throw(SystemError(string(path), Libc.ENOENT))
        return member((held, at) -> open(held, at; kwargs...), fs, first(found), resolved)
    end
    if isnothing(found)
        opts.create || throw(SystemError(string(path), Libc.ENOENT))
        vacant(fs, resolved)
    else
        exclusive && throw(SystemError(string(path), Libc.EEXIST))
        copyup(fs, resolved)
    end
    open(fs.delta, resolved; kwargs...)
end

function Base.mkdir(fs::CopyOnWriteFilesystem, path::P; kwargs...) where {P <: PlainPath}
    resolved = canonical(fs, path, false)
    isnothing(entry(fs, resolved)) || throw(SystemError(string(path), Libc.EEXIST))
    removed = vacant(fs, resolved)
    mkdir(fs.delta, resolved; kwargs...)
    removed && touch(fs.delta, joinpath(resolved, P(OPAQUE)))
    nothing
end

function Base.touch(fs::CopyOnWriteFilesystem, path::PlainPath)
    resolved = canonical(fs, path, true)
    if isnothing(entry(fs, resolved)) vacant(fs, resolved) else copyup(fs, resolved) end
    touch(fs.delta, resolved)
end

function Base.rm(fs::CopyOnWriteFilesystem, path::PlainPath; recursive::Bool = false)
    _, resolved, st = locate(fs, path, false)
    isnothing(parent(resolved)) && throw(SystemError(string(path), Libc.EBUSY))
    isdir(st) && !recursive && !isempty(children(fs, resolved)) && throw(SystemError(string(path), Libc.ENOTEMPTY))
    remains = beneath(fs, resolved)
    present(fs.delta, resolved) && removetree(fs.delta, resolved)
    remains && (raise(fs, parent(resolved)); touch(fs.delta, whiteout(resolved)))
    nothing
end

function Base.rename(fs::CopyOnWriteFilesystem, path::PlainPath, tofs::CopyOnWriteFilesystem, topath::PlainPath; replace::Bool = true)
    fs === tofs || throw(SystemError("rename", Libc.EXDEV))
    _, from, st = locate(fs, path, false)
    to = canonical(fs, topath, false)
    (isnothing(parent(from)) || isnothing(parent(to))) && throw(SystemError("rename", Libc.EBUSY))
    replace || isnothing(entry(fs, to)) || throw(SystemError(string(topath), Libc.EEXIST))
    isdir(st) && beneath(fs, from) && throw(SystemError("rename", Libc.EXDEV))
    remains = beneath(fs, from)
    copyup(fs, from)
    vacant(fs, to)
    Base.rename(fs.delta, from, fs.delta, to)
    remains && touch(fs.delta, whiteout(from))
    nothing
end

# Metadata

for (f, arguments) in METADATA
    @eval function $f(fs::CopyOnWriteFilesystem, path::PlainPath, $(arguments...))
        _, resolved = locate(fs, path)
        copyup(fs, resolved)
        $f(fs.delta, resolved, $(map(argument -> first(argument.args), arguments)...))
    end
end

# Links

function Base.symlink(target::PlainPath, fs::CopyOnWriteFilesystem, path::PlainPath)
    resolved = canonical(fs, path, false)
    isnothing(entry(fs, resolved)) || throw(SystemError(string(path), Libc.EEXIST))
    vacant(fs, resolved)
    symlink(target, fs.delta, resolved)
end

function Base.hardlink(fs::CopyOnWriteFilesystem, path::PlainPath, tofs::CopyOnWriteFilesystem, topath::PlainPath)
    fs === tofs || throw(SystemError("hardlink", Libc.EXDEV))
    _, from = locate(fs, path, false)
    to = canonical(fs, topath, false)
    isnothing(entry(fs, to)) || throw(SystemError(string(topath), Libc.EEXIST))
    copyup(fs, from)
    vacant(fs, to)
    hardlink(fs.delta, from, fs.delta, to)
end
