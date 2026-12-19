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
struct JailedFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle, P <: PlainPath{Unhandleable}} <: LayerFilesystem{F, LayerHandle{JailedFilesystem{F, H, P}, H}}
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

duplicate(::JailedFilesystem{F, H, P}, hdl::H) where {F, H, P} = handle(hdl, P(pseudoself(P)))

function components(path::P) where {P <: PlainPath}
    names = String[]
    for segment in Iterators.drop(path, Int(isabsolute(path)))
        segment == pseudoself(P) || push!(names, String(segment))
    end
    names
end

# How the filesystem within can itself resolve `names` from `start` without leaving the jail, if it can
shortcut(::JailedFilesystem, start, names::Vector{String}) = nothing
shortcut(jail::JailedFilesystem{LocalFilesystem}, start::LocalFileHandle, names::Vector{String}) =
    if start === jail.root openinroot(start, join(names, '/')) end

"""
    descend(jail::JailedFilesystem, from::H, path::P, [hops::Int]) -> H

A handle to what `path` leads to from `from` within `jail`, through every
symbolic link on the way, the last included.
"""
function descend(jail::JailedFilesystem{F, H, P}, from::H, path::P, hops::Int = 0) where {F, H, P}
    hops > MAX_SYMLINK_HOPS && throw(SystemError("resolve", Libc.ELOOP))
    start, names = if isabsolute(path) jail.root else from end, components(path)
    isempty(names) && return duplicate(jail, start)
    direct = shortcut(jail, start, names)
    isnothing(direct) || return direct
    current = duplicate(jail, start)
    for name in names
        current = try step(jail, current, name, hops) finally close(current) end
    end
    current
end

function step(jail::JailedFilesystem{F, H, P}, dir::H, name::String, hops::Int) where {F, H, P}
    if name == pseudoparent(P)
        return if samefile(stat(dir), stat(jail.root)) duplicate(jail, dir) else handle(dir, P(name)) end
    end
    hdl = handle(dir, P(name); follow = false)
    islink(stat(hdl)) || return hdl
    target = P(readlink(hdl))
    close(hdl)
    descend(jail, dir, target, hops + 1)
end

"""
    slot(jail::JailedFilesystem, from::H, path::P, follow::Bool) -> (H, Union{P, Nothing})

A handle to the directory within `jail` that holds what `path` names from
`from`, and its name there, which is not that of a symbolic link if `follow`.
The name is `nothing` where `path` itself can only be a directory.
"""
function slot(jail::JailedFilesystem{F, H, P}, from::H, path::P, follow::Bool, hops::Int = 0) where {F, H, P}
    hops > MAX_SYMLINK_HOPS && throw(SystemError("resolve", Libc.ELOOP))
    names = components(path)
    (isempty(names) || last(names) == pseudoparent(P)) && return descend(jail, from, path, hops), nothing
    dir, name = descend(jail, from, parent(path), hops), P(last(names))
    follow || return dir, name
    islink(lstat(dir, name)) || return dir, name
    try
        slot(jail, dir, P(readlink(dir, name)), true, hops + 1)
    finally
        close(dir)
    end
end

function placed(f::Fn, base::JailBase, path::AbstractPath; follow::Bool = false) where {Fn}
    dir, name = slot(filesystem(base), origin(base), path, follow)
    try
        isnothing(name) && throw(SystemError(string(path), Libc.EBUSY))
        f(dir, name)
    finally
        close(dir)
    end
end

function within(base::JailBase, path::AbstractPath; follow::Bool = true)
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

Base.stat(base::JailBase, path::AbstractPath) = orabsent(() -> resolved(stat, base, path), string(path))
Base.open(base::JailBase, path::AbstractPath; kwargs...) = placed((dir, name) -> open(dir, name; kwargs...), base, path; follow = true)

for f in (:isreadable, :iswritable, :isexecutable)
    @eval function Base.$f(base::JailBase, path::AbstractPath)
        ispath(stat(base, path)) || return false
        hdl = within(base, path)
        try $f(hdl) finally close(hdl) end
    end
end

# The entries of a directory resolve from a handle to it, as any other path of the jail does
function children(base::JailBase, path::P) where {P <: AbstractPath}
    dir = within(base, path)
    entries = children(dir)
    isnothing(entries) && (close(dir); return)
    here = LayerHandle(filesystem(base), dir)
    [RelativePath(here, P(String(basename(entry)))) for entry in entries]
end

children(hdl::LayerHandle{<:JailedFilesystem{F, H, P}}) where {F, H, P} = children(hdl, P(pseudoself(P)))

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

for (f, arguments) in METADATA
    names = map(argument -> first(argument.args), arguments)
    @eval $f(base::JailBase, path::AbstractPath, $(arguments...)) = resolved(hdl -> $f(hdl, $(names...)), base, path)
end

# Links

Base.lstat(base::JailBase, path::AbstractPath) = orabsent(() -> resolved(stat, base, path; follow = false), string(path))
Base.readlink(base::JailBase, path::AbstractPath) = resolved(readlink, base, path; follow = false)
Base.symlink(target::AbstractString, base::JailBase, path::AbstractPath) = placed((dir, name) -> symlink(target, dir, name), base, path)

Base.close(jail::JailedFilesystem) = close(jail.root)
