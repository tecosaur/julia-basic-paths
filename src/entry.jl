"""
    Entry{H, D} <: AbstractResolvable{H}
    Entry(dir::AbstractFileHandle, at::Path, name::AbstractString, [kind::Integer = 0])

An entry of a directory: its `name` there, and the `kind` that the listing told
for it, as the type bits of a mode (`S_IFDIR` and the like), or zero where it
told none.

`dir` is a handle to the directory and `at` its path, absolute or from the
handle that the listing began from. An entry is reached through `dir` and its
name for as long as that handle is open, as it is until the listing has been
read to its end, and by its path, `at` and its name, after.

`parent(entry)` is `at`, and `joinpath(entry)` the entry's own path.
"""
struct Entry{H <: AbstractFileHandle, D <: ActualPath} <: AbstractResolvable{H}
    dir::H
    at::D
    name::String
    kind::UInt16
end

# An item of a listing is a name, or a name and the kind that was told for it
named(name::AbstractString) = String(name) => 0x0000
named(item::Pair) = item

Entry(dir::AbstractFileHandle, at::ActualPath, item::Union{AbstractString, Pair}) = Entry(dir, at, named(item)...)

filesystem(entry::Entry) = filesystem(entry.dir)
Base.basename(entry::Entry) = entry.name
Base.parent(entry::Entry) = entry.at
Base.joinpath(entry::Entry, rest::PlainPath{Unhandleable}...) = joinpath(joinname(entry.at, entry.name), rest...)

Base.show(io::IO, entry::Entry) = print(io, "Entry(", repr(entry.name), ')')

# `f` of what an entry is reached from and its name there: its directory's handle while that is open, and its path after
@inline function through(f::F, entry::Entry, arguments::Vararg{Any, N}; kwargs...) where {F, N}
    isopen(entry.dir) && return f(entry.dir, segment(pathtype(entry.at), entry.name), arguments...; kwargs...)
    path = joinname(entry.at, entry.name)
    f(base(path), path.path, arguments...; kwargs...)
end

Base.lstat(entry::Entry) = through(lstat, entry)
Base.stat(entry::Entry) = if entry.kind in (0x0000, S_IFLNK) through(stat, entry) else lstat(entry) end
Base.islink(entry::Entry) = if iszero(entry.kind) islink(lstat(entry)) else entry.kind == S_IFLNK end
Base.ispath(entry::Entry) = ispath(stat(entry))

# The listing told what an entry is, unless it is a link, which is whatever it leads to
for (f, kind) in ((:isdir, S_IFDIR), (:isfile, S_IFREG), (:isfifo, S_IFIFO), (:issocket, S_IFSOCK), (:ischardev, S_IFCHR), (:isblockdev, S_IFBLK))
    @eval function Base.$f(entry::Entry)
        entry.kind in (0x0000, S_IFLNK) && return $f(stat(entry))
        entry.kind == $kind
    end
end

for f in (:filemode, :filesize, :mtime, :ctime)
    @eval Base.$f(entry::Entry) = $f(present(stat(entry), entry.name))
end

for f in (:handle, :(Base.open), :(Base.isreadable), :(Base.iswritable), :(Base.isexecutable))
    @eval $f(entry::Entry; kwargs...) = through($f, entry; kwargs...)
end

Base.readlink(entry::Entry) = linkpath(() -> entry.at, pathtype(entry.at), through(linktext, entry))

# Listings

# The path of what a handle is of, from that handle
self(hdl::AbstractFileHandle) = RelativePath(hdl, pathtype(hdl)(pseudoself(pathtype(hdl))))

# What a filesystem's `children` gave, a handle to a directory and the items in it, as the entries of the directory `at`
struct Listing{H <: AbstractFileHandle, D <: ActualPath, I}
    dir::H
    at::D
    items::I
end

entries(::Nothing, ::ActualPath) = nothing
entries((dir, items)::Pair, at::ActualPath) = Listing(dir, at, items)

Base.IteratorSize(::Type{<:Listing}) = Base.SizeUnknown()
Base.eltype(::Type{Listing{H, D, I}}) where {H, D, I} = Entry{H, D}

function Base.iterate(listing::Listing, state...)
    next = iterate(listing.items, state...)
    isnothing(next) && return
    Entry(listing.dir, listing.at, first(next)), last(next)
end

Base.isopen(listing::Listing) = isopen(listing.dir)
donewith(listing::Listing) = donewith(listing.items)

children(path::ActualPath) = entries(children(base(path), path.path), directory(base(path), path.path))
children(hdl::AbstractFileHandle) = children(self(hdl))
children(entry::Entry) = entries(through(children, entry), joinname(entry.at, entry.name))
