"""
    FilePath{F <: AbstractFilesystem, P <: PlainPath, H} <: PlainPath{H}
    FilePath(fs::AbstractFilesystem, path::PlainPath)

The pure path `path` located within the filesystem `fs`, resolvable to one of
its handles (of type `H`).

This is the path type of every filesystem. Path operations act on `path` and
keep `fs`; paths of different filesystems are never equal and cannot be joined.

`H` is determined by `F`, and so can be left off: `FilePath{F, P}` matches the
paths of `F`. That form is not a concrete type, though. In signatures and fields
prefer [`Path`](@ref) or a type parameter, and where the concrete type is
wanted use an alias such as `LocalFilepath`.

# Examples

```julia
path = FilePath(MemoryFilesystem(), PosixPath("/a/b"))
parent(path) # the path `/a`, within the same filesystem
```
"""
struct FilePath{F <: AbstractFilesystem, P <: PlainPath{Unbound}, H <: AbstractFileHandle} <: PlainPath{H}
    fs::F
    path::P
    FilePath(fs::F, path::P) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}, P <: PlainPath{Unbound}} =
        new{F, P, H}(fs, path)
end

filesystem(path::FilePath) = path.fs
root(fs::AbstractFilesystem) = FilePath(fs, parse(pathtype(fs), "/"))
pathtype(::FilePath{<:Any, P}) where {P} = P
pathtype(::RelativePath{<:Any, P}) where {P} = P
genericpath(path::FilePath) = genericpath(path.path)

separator(::Type{<:FilePath{<:Any, P}}) where {P} = separator(P)
pseudoself(::Type{<:FilePath{<:Any, P}}) where {P} = pseudoself(P)
pseudoparent(::Type{<:FilePath{<:Any, P}}) where {P} = pseudoparent(P)

Base.convert(::Type{P}, path::FilePath{<:Any, P}) where {P <: PlainPath{Unbound}} = path.path

validate_path(E::Type{<:InvalidSegment}, ::Type{<:FilePath{<:Any, P}}, segment::AbstractString, multipart::Bool = true) where {P} =
    validate_path(E, P, segment, multipart)

Base.joinpath(a::FilePath, b::PlainPath) = FilePath(a.fs, joinpath(a.path, b))

function Base.relpath(path::FilePath, start::FilePath)
    path.fs === start.fs || throw(ArgumentError("Cannot express $path relative to $start: they are in different filesystems."))
    relpath(path.path, start.path)
end

Base.joinpath(a::FilePath{<:Any, P}, b::P, c::P, rest::Vararg{P, N}) where {P <: PlainPath{Unbound}, N} = FilePath(a.fs, joinpath(a.path, b, c, rest...))

function Base.joinpath(a::FilePath, b::FilePath)
    a.fs === b.fs ||
        throw(ArgumentError(string("Cannot join $a with $b, a path of a different filesystem. ",
                                   "Join with its pure path (`convert($(typeof(b.path)), path)`) instead, ",
                                   "if it should be reinterpreted within the first filesystem.")))
    FilePath(a.fs, joinpath(a.path, b.path))
end

# A path joined onto a handle is resolved from it
Base.joinpath(dir::AbstractFileHandle, path::PlainPath{Unbound}, rest::Vararg{PlainPath{Unbound}, N}) where {N} =
    RelativePath(dir, joinpath(path, rest...))
Base.joinpath(path::RelativePath, rest::Vararg{PlainPath{Unbound}, N}) where {N} = joinpath(path.parent, path.path, rest...)

Base.joinpath(a::PlainPath, b::FilePath) =
    throw(ArgumentError("Cannot join $b, a path within a filesystem, onto the pure path $a. Join its pure path (`convert($(typeof(b.path)), path)`) instead."))

Base.:(==)(a::T, b::T) where {T <: FilePath} = a.fs === b.fs && a.path == b.path
Base.hash(path::FilePath, h::UInt) = hash(path.path, hash(path.fs, h))

Base.startswith(a::T, b::T) where {T <: FilePath} = a.fs === b.fs && startswith(a.path, b.path)
Base.endswith(a::T, b::T) where {T <: FilePath} = a.fs === b.fs && endswith(a.path, b.path)

# Filesystem operations

const ActualPath = Union{FilePath, RelativePath}

base(path::FilePath) = path.fs
base(path::RelativePath) = path.parent

filesystem(path::RelativePath) = filesystem(path.parent)

# The pure path `pure` in place of that of `path`, from the same base
rebased(path::FilePath, pure::PlainPath) = FilePath(path.fs, pure)
rebased(path::RelativePath, pure::PlainPath) = RelativePath(path.parent, pure)
rebased(::ActualPath, ::Nothing) = nothing

root(path::FilePath) = rebased(path, root(path.path))
Base.parent(path::ActualPath) = rebased(path, parent(path.path))
Base.basename(path::ActualPath) = basename(path.path)
withext(path::ActualPath, ext::AbstractString) = rebased(path, withext(path.path, ext))
joinname(dir::ActualPath, name::Union{String, SubString{String}}) = rebased(dir, joinname(dir.path, name))

# `f` of the base that `x` is reached from, a filesystem or a handle, and its path from there. Each operation on a
# path is written once in terms of this, which is all that a new kind of path has to give.
@inline withbase(f::F, path::ActualPath, arguments::Vararg{Any, N}; kwargs...) where {F, N} = f(base(path), path.path, arguments...; kwargs...)

withbase(f, hdl::AbstractFileHandle, arguments...; kwargs...) =
    throw(ArgumentError("This operation acts on a name in a directory, and $hdl is a handle to the file itself. Use a path or a directory entry."))

# `f` of the base and path of each of two, for an operation from one to the other
@inline withbases(f::F, from::Path, to::Path, arguments::Vararg{Any, N}; kwargs...) where {F, N} =
    withbase((base, path) -> withbase((tobase, topath) -> f(base, path, tobase, topath, arguments...; kwargs...), to), from)

# Reading

for f in (:handle, :linktext, :(Base.stat), :(Base.lstat), :(Base.open), :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable))
    @eval $f(x::Path; kwargs...) = withbase($f, x; kwargs...)
end

# What the entries of the directory at `path` from `base` give as its path, unless they are told another
directory(fs::AbstractFilesystem, path::PlainPath{Unbound}) = FilePath(fs, path)
directory(hdl::AbstractFileHandle, path::PlainPath{Unbound}) = RelativePath(hdl, path)

for f in (:ispath, :isdir, :isfile, :isfifo, :issocket, :ischardev, :isblockdev)
    @eval Base.$f(x::Path) = $f(stat(x))
end

Base.islink(x::Path) = islink(lstat(x))

# A path that leads nowhere is not anything, but has no size or times to give
function present(x::Path)
    st = stat(x)
    ispath(st) && return st
    withbase((base, path) -> failed("stat", path, Libc.ENOENT), x)
end

for f in (:filemode, :filesize, :mtime, :ctime, :uperm, :gperm, :operm, :issetuid, :issetgid, :issticky)
    @eval Base.$f(x::Path) = $f(present(x))
end

# Writing

for f in (:mkdir, :mkpath, :touch)
    @eval Base.$f(x::Path; kwargs...) = (withbase(Base.$f, x; kwargs...); x)
end

function Base.rm(x::Path; recursive::Bool = false)
    if recursive withbase(removetree, x) else withbase(rm, x) end
    x
end

Base.readdir(dir::Path) = sort!(entrynames(children(dir)))

Base.rename(src::Path, dst::Path; kwargs...) = (withbases(Base.rename, src, dst; kwargs...); dst)
Base.truncate(x::Path, size::Integer) = (withbase(truncate, x, size); x)

for f in (:(Base.chmod), :(Base.chown), :utime)
    @eval $f(x::Path, settings::Real...) = (withbase($f, x, settings...); x)
end

Base.write(x::Path, data, more...) = open(io -> write(io, data, more...), x; write = true, create = true, truncate = true)

# Copying and moving

const UNMOVABLE = (Libc.EXDEV, Libc.EOPNOTSUPP)

function Base.cp(src::Path, dst::Path; force::Bool = false, follow_symlinks::Bool = false)
    inside(dst, src) && throw(ArgumentError("Cannot copy $src to $dst, which is within it."))
    replacing(from -> withbases(copytree, from, dst, follow_symlinks), "copy", src, dst, force)
    dst
end

function Base.mv(src::Path, dst::Path; force::Bool = false)
    try
        Base.rename(src, dst; replace = force)
    catch err
        err isa Union{SystemError, FilesystemError} || rethrow()
        across = errorcode(err) in UNMOVABLE
        across || ispath(lstat(dst)) || rethrow()
        across || force || throw(occupied("move", src, dst))
        replacing("move", src, dst, force) do from
            across || return Base.rename(from, dst)
            withbases(copytree, from, dst, false)
            rm(from; recursive = true)
        end
    end
    dst
end

"""
    replacing(place, operation::String, src::Path, dst::Path, force::Bool)

Have `place(src)` put something new at `dst`, in place of what is there if
`force`. Otherwise it is for `place` to find that there is something, as it
might appear after a look.

What is there is moved aside first, removed once `place` has returned, and
moved back should it throw. `src` is passed on as it is reached from a handle
on its directory, where it is still found when it lies within `dst`. A `dst`
that cannot be moved aside is removed beforehand.
"""
function replacing(place, operation::String, src::Path, dst::Path, force::Bool)
    if !force
        try
            return place(src)
        catch err
            err isa ExistingPath && throw(occupied(operation, src, dst))
            rethrow()
        end
    end
    there = lstat(dst)
    ispath(there) || return place(src)
    sameentry(stat(src), src, if islink(there) stat(dst) else there end, dst) && throw(ArgumentError("Cannot $operation $src onto itself."))
    suffix = string('.', rand(UInt32), ".replaced")
    aside(path) = typeof(path)(string(path, suffix))
    anchored(src) do held
        try
            withbase((base, path) -> Base.rename(base, path, base, aside(path); replace = false), dst)
        catch err
            err isa Union{SystemError, FilesystemError} && errorcode(err) in UNMOVABLE && !inside(src, dst) || rethrow()
            rm(dst; recursive = true)
            return place(held)
        end
        try
            place(held)
        catch
            ispath(lstat(dst)) && rm(dst; recursive = true)
            withbase((base, path) -> Base.rename(base, aside(path), base, path), dst)
            rethrow()
        end
        withbase((base, path) -> removetree(base, aside(path)), dst)
    end
end

occupied(operation::String, src::Path, dst::Path) =
    ArgumentError("Cannot $operation $src to $dst, which exists. Pass `force = true` to replace it.")

# Without inodes every entry reports zero, and those of two filesystems can be numbered alike
sameentry(a::AbstractStatus, base, b::AbstractStatus, tobase) = filesystem(base) === filesystem(tobase) && samefile(a, b)

# Two equal paths refer to the same file, if it exists
function Base.samefile(a::Path, b::Path)
    st = stat(a)
    ispath(st) && (a == b || sameentry(st, a, stat(b), b))
end

"""
    realpath(path::Path) -> FilePath
    realpath(base::Union{AbstractFilesystem, AbstractFileHandle}, text::AbstractString) -> FilePath

Return the path that `path` resolves to, following every symbolic link along
the way. Throws `MissingPath` if `path` does not exist.

Given `text`, each `..` in it is resolved as the filesystem resolves it: `a/..`
is the parent of wherever `a` leads, which is not the directory that holds `a`
when `a` is a symbolic link. A path cannot hold a `..` after a name, so use
this form for text from outside the program, such as a command-line argument.

# Examples

```julia
realpath(LocalFilesystem(), "bin/../share") # the `share` beside wherever `bin` leads
joinpath(parent(realpath(p"bin")), p"share") # the same, from a path
```
"""
Base.realpath(x::Path) = withbase((base, path) -> realpath(base, String(path)), x)
Base.realpath(hdl::AbstractFileHandle) = FilePath(filesystem(hdl), whereabouts(hdl, ""))

function Base.realpath(base::FilesystemBase, text::AbstractString)
    fs, P = filesystem(base), pathtype(base)
    from, names = steps(P, String(text))
    done = @something from whereabouts(base, text)
    pending, hops = reverse!(collect(names)), 0
    while !isempty(pending)
        name = pop!(pending)
        if name == pseudoparent(P)
            done = something(parent(done), done)
            continue
        end
        next = joinname(done, name)
        st = lstat(fs, next)
        ispath(st) || failed("realpath", text, Libc.ENOENT)
        if !islink(st)
            isdir(st) || isempty(pending) || failed("realpath", text, Libc.ENOTDIR)
            done = next
            continue
        end
        (hops += 1) > MAX_SYMLINK_HOPS && failed("realpath", text, Libc.ELOOP)
        from, names = steps(P, linktext(fs, next))
        isnothing(from) || (done = from)
        append!(pending, reverse!(collect(names)))
    end
    FilePath(fs, done)
end

# Where relative text is resolved from
whereabouts(::AbstractFilesystem, text) = throw(ArgumentError("Cannot resolve the relative path $text. Use an absolute path."))
function whereabouts(hdl::AbstractFileHandle, text)
    at = @something pathof(hdl) failed("realpath", text, Libc.ENOENT)
    realpath(at).path
end

# Whether `inner` is written as a path beneath `outer`, which is not to say that it leads there
inside(inner::P, outer::P) where {P <: FilePath} = inner != outer && startswith(inner, outer)
inside(::Path, ::Path) = false

# `x` as it is reached from a handle on its directory, which still leads to it once that directory is moved
function anchored(f, x::Path)
    above, name = parent(x), basename(x)
    (isnothing(above) || isnothing(name) || name == pseudoself(pathtype(x))) && return f(x)
    handle(dir -> f(RelativePath(dir, segment(pathtype(x), String(name)))), above)
end

function copytree(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath, follow_symlinks::Bool, into = nothing)
    st = if follow_symlinks stat(base, path) else lstat(base, path) end
    if islink(st)
        text = linktext(base, path)
        symlink(tobase, topath, if path isa typeof(topath) text else String(convert(typeof(topath), parse(typeof(path), text))) end)
    elseif isdir(st)
        !isnothing(into) && sameentry(st, base, into, tobase) &&
            throw(ArgumentError("Cannot copy a directory into itself: $path is where the copy is being made."))
        mkdir(tobase, topath)
        dir, todir = handle(base, path), handle(tobase, topath)
        try
            into = @something into stat(todir)
            for name in entrynames(children(dir))
                copytree(dir, typeof(path)(name), todir, typeof(topath)(name), follow_symlinks, into)
            end
        finally
            close(dir)
            close(todir)
        end
    else
        copyfile(base, path, tobase, topath)
    end
    nothing
end

# Links

function Base.ismount(x::Path)
    here, above = lstat(x), lstat(something(parent(x), x))
    isdir(here) || return false
    (device, inode), (updevice, upinode) = @something(fileid(here), return false), @something(fileid(above), return false)
    device != updevice || inode == upinode
end

"""
    readlink(link::Path) -> PlainPath

Return the path that the symbolic link `link` holds, which is relative to the
directory of `link` unless it is absolute. The link is not followed.

If the text of the link has a `..` after a name that is itself a symbolic link,
the result is an absolute path from that link's target, as a relative path
would lead elsewhere.
"""
Base.readlink(link::Path) = linkpath(() -> something(parent(link), link), pathtype(link), linktext(link))
Base.readlink(hdl::AbstractFileHandle) =
    linkpath(() -> something(parent(@something pathof(hdl) failed("readlink", "", Libc.ENOENT))), pathtype(hdl), linktext(hdl))

# The path that the `text` of a link in `dir()` leads to. A `..` after a name drops that name, unless the name is a
# symbolic link to somewhere: the path then continues from the link's target.
function linkpath(dir::F, ::Type{P}, text::String) where {F, P <: PlainPath}
    path, up = parse(P, text), pseudoparent(P)
    (isnothing(up) || !occursin(up, text)) && return path
    from, names = steps(P, text)
    !isnothing(from) + count(Returns(true), names) == length(path) && return path # which has dropped none of them
    at = @something from P(pseudoself(P))
    for name in names
        if name != up
            at = joinname(at, name)
            continue
        end
        if !isnothing(basename(at)) && at != P(pseudoself(P))
            here = if isabsolute(at) FilePath(filesystem(dir()), at) else joinpath(dir(), at) end
            islink(lstat(here)) && ispath(stat(here)) && (at = realpath(here).path)
        end
        at = something(parent(at), at)
    end
    at
end

function Base.symlink(target::PlainPath, link::Path)
    target isa pathtype(link) ||
        throw(ArgumentError("Cannot make $link a link to $target, a $(typeof(target)): paths there are of type $(pathtype(link))."))
    withbase(symlink, link, String(target))
    link
end

function Base.symlink(target::FilePath, link::Path)
    target.fs === filesystem(link) ||
        throw(ArgumentError("Cannot make $link a link to $target, which is in another filesystem: a link leads to a path of its own filesystem."))
    symlink(target.path, link)
end

"""
    hardlink(src::Path, dst::Path) -> dst

Give the file at `src` the further name `dst`.

Where `src` is a handle, it is the very file that the handle is of that gains
the name, whatever has since been put at the path it was taken from. Not every
filesystem can do this: it is an `UnsupportedOperation` where one cannot.
"""
Base.hardlink(src::Path, dst::Path) = (withbases(hardlink, src, dst); dst)
Base.hardlink(src::AbstractFileHandle, dst::Path) = (withbase((tobase, topath) -> hardlink(src, tobase, topath), dst); dst)

# Handles that are paths

"""
    PathBacked{F, H} <: AbstractFileHandle{F, H}

Abstract type of a handle that is no more than a path within its filesystem,
which `pathof` gives. An operation on it is that operation on that path, and
one from it joins the path it is given on.
"""
abstract type PathBacked{F, H} <: AbstractFileHandle{F, H} end

filesystem(hdl::PathBacked) = filesystem(pathof(hdl))

genericop(f::Fn, hdl::PathBacked, path::PlainPath, arguments::Vararg{Any, N}; kwargs...) where {Fn, N} = withbase(f, joinpath(pathof(hdl), path), arguments...; kwargs...)
genericop(f::Fn, hdl::PathBacked, settings::Vararg{Real, N}; kwargs...) where {Fn, N} = withbase(f, pathof(hdl), settings...; kwargs...)
Base.stat(hdl::PathBacked) = present(pathof(hdl))
removetree(hdl::PathBacked, path::PlainPath) = withbase(removetree, joinpath(pathof(hdl), path))

# Either end of a transfer may be such a handle
located(fs::AbstractFilesystem, path::PlainPath) = fs, path
located(hdl::PathBacked, path::PlainPath) = withbase(tuple, joinpath(pathof(hdl), path))

transfer(f::Fn, hdl::PathBacked, path::PlainPath, tobase::Union{AbstractFilesystem, PathBacked}, topath::PlainPath; kwargs...) where {Fn} =
    f(located(hdl, path)..., located(tobase, topath)...; kwargs...)
transfer(f::Fn, fs::AbstractFilesystem, path::PlainPath, hdl::PathBacked, topath::PlainPath; kwargs...) where {Fn} =
    f(fs, path, located(hdl, topath)...; kwargs...)
copyfile(hdl::PathBacked, path::PlainPath, tobase::Union{AbstractFilesystem, PathBacked}, topath::PlainPath) = copyfile(located(hdl, path)..., located(tobase, topath)...)
copyfile(fs::AbstractFilesystem, path::PlainPath, hdl::PathBacked, topath::PlainPath) = copyfile(fs, path, located(hdl, topath)...)
Base.hardlink(hdl::PathBacked, tobase::Union{AbstractFilesystem, PathBacked}, topath::PlainPath) =
    withbase(hardlink, pathof(hdl), located(tobase, topath)...)

"""
    PathHandle{F, P <: PlainPath} <: PathBacked{F, PathHandle{F, P}}

A handle that is the filesystem `fs` and the full `path` of a resource within
it, for filesystems that have no other way to refer to one.

A filesystem that names `PathHandle{F, P}` as its handle type implements each
operation for itself and a `P` only. `handle` then performs no lookup, every
operation on a `PathHandle` is that operation on its `fs` and `path`, and every
operation from one joins the relative path onto its own. One taken without
following (`follow = false`) gives the `lstat` of its path as its `stat`.

# Examples

```julia
struct KeyValueFilesystem <: AbstractFilesystem{PathHandle{KeyValueFilesystem, PosixPath}}
    objects::Dict{String, Vector{UInt8}}
end
```
"""
struct PathHandle{F, P <: PlainPath{Unbound}} <: PathBacked{F, PathHandle{F, P}}
    fs::F
    path::P
    follow::Bool
end

PathHandle(fs, path) = PathHandle(fs, path, true)

pathtype(::Type{<:AbstractFilesystem{PathHandle{F, P}}}) where {F, P} = P

Base.pathof(hdl::PathHandle) = FilePath(hdl.fs, hdl.path)

handle(fs::AbstractFilesystem{PathHandle{F, P}}, path::P; read::Bool = false, write::Bool = false,
       follow::Bool = true) where {F, P <: PlainPath{Unbound}} =
    PathHandle(fs, path, follow)

Base.stat(hdl::PathHandle) = present(if hdl.follow stat(hdl.fs, hdl.path) else lstat(hdl.fs, hdl.path) end, hdl.path)
