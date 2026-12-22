"""
    JailedFilesystem(root::Path) <: LayerFilesystem

The directory `root` as a filesystem of its own, which no path leads out of.

Within it `root` is `/`: an absolute path, and an absolute symbolic link, lead
from there, and the parent of `root` is `root` itself. Paths are walked one
component at a time from a handle to `root`, never following a link without
first reading where it leads.

With the local filesystem on Linux, the directories of a path given from the
root are resolved by the kernel in one step (`openat2` with `RESOLVE_IN_ROOT`),
which nothing can interfere with. Otherwise a directory moved out of `root`
during a walk, or a link put in place of the last component of a path between
its being checked and used, can lead outside.
"""
struct JailedFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle, P <: PlainPath{Unhandleable}} <:
       LayerFilesystem{F, LayerHandle{JailedFilesystem{F, H, P}, H}}
    fs::F
    root::H
    function JailedFilesystem(root::ActualPath)
        hdl = handle(root)
        isdir(stat(hdl)) || throw(ArgumentError("Cannot make a jail of $root, which is not a directory"))
        new{typeof(filesystem(hdl)), typeof(hdl), typeof(root.path)}(filesystem(hdl), hdl)
    end
end

const JailBase = LayerBase{<:JailedFilesystem}

origin(jail::JailedFilesystem) = jail.root
origin(hdl::LayerHandle{<:JailedFilesystem}) = hdl.handle

# Resolution

# Resolution starts from the root, or from a handle of any kind that the filesystem within lists by
duplicate(::JailedFilesystem{F, H, P}, hdl::AbstractFileHandle) where {F, H, P} = handle(hdl, P(pseudoself(P)))

# What `inroot` gives for `path` from `start`, where the filesystem within can itself resolve that without leaving the jail
shortcut(inroot, ::JailedFilesystem, start, path::Union{PlainPath, String}, follow::Bool) = nothing
shortcut(inroot::F, jail::JailedFilesystem{LocalFilesystem}, start::LocalFileHandle, path::Union{PlainPath, String}, follow::Bool) where {F} =
    if start === jail.root || !isempty(rootprefix(PosixPath, String(path))) inroot(jail.root, String(path), follow) end

"""
    descend(jail::JailedFilesystem, from::AbstractFileHandle, path::Union{P, String}, [hops::Int]) -> H

A handle to what `path`, or the text of a link, leads to from `from` within
`jail`, through every symbolic link on the way, the last included.
"""
function descend(jail::JailedFilesystem{F, H, P}, from::AbstractFileHandle, path::Union{P, String}, hops::Int = 0) where {F, H, P}
    hops > MAX_SYMLINK_HOPS && failed("resolve", "", Libc.ELOOP)
    top, names = steps(P, String(path))
    start = if isnothing(top) from else jail.root end
    isempty(names) && return duplicate(jail, start)
    direct = shortcut(openinroot, jail, start, path, true)
    isnothing(direct) || return direct
    current = duplicate(jail, start)
    for name in names
        current = try step(jail, current, name, hops) finally close(current) end
    end
    current
end

function step(jail::JailedFilesystem{F, H, P}, dir::H, name::SubString{String}, hops::Int) where {F, H, P}
    if name == pseudoparent(P)
        return if samefile(stat(dir), stat(jail.root)) duplicate(jail, dir) else handle(dir, P(name)) end
    end
    hdl = handle(dir, P(name); follow = false)
    islink(stat(hdl)) || return hdl
    target = linktext(hdl)
    close(hdl)
    descend(jail, dir, target, hops + 1)
end

"""
    slot(jail::JailedFilesystem, from::AbstractFileHandle, path::Union{P, String}, follow::Bool) -> (H, Union{P, Nothing})

A handle to the directory within `jail` that holds what `path`, or the text of
a link, names from `from`, and its name there, which is not that of a symbolic
link if `follow`. The name is `nothing` where `path` itself can only be a
directory.
"""
function slot(jail::JailedFilesystem{F, H, P}, from::AbstractFileHandle, path::Union{P, String}, follow::Bool, hops::Int = 0) where {F, H, P}
    hops > MAX_SYMLINK_HOPS && failed("resolve", "", Libc.ELOOP)
    held, above = final(last(steps(P, String(path))))
    (isnothing(held) || held == pseudoparent(P)) && return descend(jail, from, path, hops), nothing
    dir, name = descend(jail, from, above, hops), P(held)
    follow || return dir, name
    islink(lstat(dir, name)) || return dir, name
    try
        slot(jail, dir, linktext(dir, name), true, hops + 1)
    finally
        close(dir)
    end
end

function placed(f::Fn, base::JailBase, path::AbstractPath; follow::Bool = false) where {Fn}
    dir, name = slot(filesystem(base), origin(base), path, follow)
    try
        isnothing(name) && failed("resolve", path, Libc.EBUSY)
        f(dir, name)
    finally
        close(dir)
    end
end

function within(base::JailBase, path::AbstractPath; follow::Bool = true)
    direct = shortcut(openinroot, filesystem(base), origin(base), path, follow)
    isnothing(direct) || return direct
    dir, name = slot(filesystem(base), origin(base), path, follow)
    isnothing(name) && return dir
    try
        handle(dir, name; follow = false)
    finally
        close(dir)
    end
end

function resolved(f::Fn, base::JailBase, path::AbstractPath; follow::Bool = true) where {Fn}
    hdl = within(base, path; follow)
    try
        f(hdl)
    finally
        close(hdl)
    end
end

# Reading

handle(base::JailBase, path::AbstractPath; follow::Bool = true, kwargs...) = LayerHandle(filesystem(base), within(base, path; follow))

statwithin(base::JailBase, path::AbstractPath, follow::Bool) =
    @something shortcut(statinroot, filesystem(base), origin(base), path, follow) orabsent(() -> resolved(stat, base, path; follow))

Base.stat(base::JailBase, path::AbstractPath) = statwithin(base, path, true)
function Base.open(base::JailBase, path::AbstractPath; kwargs...)
    direct = shortcut((root, at, _) -> openioinroot(root, at; kwargs...), filesystem(base), origin(base), path, true)
    isnothing(direct) || return direct
    placed((dir, name) -> open(dir, name; kwargs...), base, path; follow = true)
end

for f in (:isreadable, :iswritable, :isexecutable)
    @eval function Base.$f(base::JailBase, path::AbstractPath)
        ispath(stat(base, path)) || return false
        hdl = within(base, path)
        try $f(hdl) finally close(hdl) end
    end
end

# The directory is listed from a handle to it, which is not needed once the listing has one of its own
function children(base::JailBase, path::AbstractPath)
    dir = try
        within(base, path)
    catch err
        err isa MissingPath && err.errnum == Libc.ENOTDIR || rethrow()
        return
    end
    try
        listed(filesystem(base), children(dir, self(dir).path))
    finally
        close(dir)
    end
end

# Writing

removetree(base::JailBase, path::AbstractPath) = placed(removetree, base, path)

for (f, follow) in ((:mkdir, false), (:rm, false), (:touch, true))
    @eval Base.$f(base::JailBase, path::AbstractPath; kwargs...) =
        placed((dir, name) -> $f(dir, name; kwargs...), base, path; follow = $follow)
end

for f in (:rename, :hardlink)
    @eval Base.$f(base::JailBase, path::AbstractPath, tobase::JailBase, topath::AbstractPath; kwargs...) =
        placed(base, path) do dir, name
            placed((todir, toname) -> Base.$f(dir, name, todir, toname; kwargs...), tobase, topath)
        end
end

Base.hardlink(hdl::LayerHandle{<:JailedFilesystem}, tobase::JailBase, topath::AbstractPath) =
    placed((todir, toname) -> hardlink(hdl.handle, todir, toname), tobase, topath)

for (f, arguments) in METADATA
    names = map(argument -> first(argument.args), arguments)
    @eval $f(base::JailBase, path::AbstractPath, $(arguments...)) = resolved(hdl -> $f(hdl, $(names...)), base, path)
end

# Links

Base.lstat(base::JailBase, path::AbstractPath) = statwithin(base, path, false)

# One name beneath a handle, unfollowed, is in the directory of that handle and nowhere else
Base.lstat(hdl::LayerHandle{<:JailedFilesystem}, path::PlainPath) =
    if isname(path) lstat(hdl.handle, path) else statwithin(hdl, path, false) end
linktext(base::JailBase, path::AbstractPath) = resolved(linktext, base, path; follow = false)
Base.symlink(target::String, base::JailBase, path::AbstractPath) = placed((dir, name) -> symlink(target, dir, name), base, path)

# Where a handle is from the root of its jail, which is nowhere once it has been moved out
function Base.pathof(hdl::LayerHandle{<:JailedFilesystem})
    jail = filesystem(hdl)
    at, top = pathof(hdl.handle), pathof(jail.root)
    (isnothing(at) || isnothing(top) || !(at.path == top.path || startswith(at.path, top.path))) && return
    FilePath(jail, joinpath(something(root(top.path)), relpath(at.path, top.path)))
end

Base.close(jail::JailedFilesystem) = close(jail.root)
