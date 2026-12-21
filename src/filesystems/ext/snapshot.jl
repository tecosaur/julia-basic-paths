struct TreeEntry
    name::String
    mode::UInt16
    id::UInt64
end

"""
    ObjectStore()

A store of file contents and directory listings, each kept once under the hash
of what it holds, as git keeps blobs and trees.
"""
struct ObjectStore
    blobs::Dict{UInt64, Vector{UInt8}}
    trees::Dict{UInt64, Vector{TreeEntry}}
end

ObjectStore() = ObjectStore(Dict{UInt64, Vector{UInt8}}(), Dict{UInt64, Vector{TreeEntry}}())

typegroup
    """
        SnapshotFilesystem(store::ObjectStore, root::Path) <: AbstractFilesystem{ObjectHandle}

    The directory `root` as it is now, kept in `store`: a read-only filesystem
    that cannot change. Snapshots in one store share all that they have in common.

    There are no times and no owners, only what is needed to tell one tree from
    another: names, contents, and whether a file is executable.
    """
    struct SnapshotFilesystem <: AbstractFilesystem{ObjectHandle}
        store::ObjectStore
        root::UInt64
    end

    """
        ObjectHandle <: AbstractFileHandle{SnapshotFilesystem, ObjectHandle}

    Handle to an object of a snapshot, which is its hash and nothing more. An
    object does not know where it is kept, so there is no parent to reach from one:
    `..` leads only as far back as the handle that a path set out from.
    """
    struct ObjectHandle <: AbstractFileHandle{SnapshotFilesystem, ObjectHandle}
        fs::SnapshotFilesystem
        id::UInt64
        mode::UInt16
    end
end

SnapshotFilesystem(store::ObjectStore, root::ActualPath) = SnapshotFilesystem(store, record!(store, root).id)

Base.isreadonly(::SnapshotFilesystem) = true
filesystem(hdl::ObjectHandle) = hdl.fs

# Taking a snapshot

function record!(store::ObjectStore, path::ActualPath)
    st = lstat(path)
    if islink(st)
        TreeEntry(basename(path), S_IFLNK | 0o777, keep!(store.blobs, Vector{UInt8}(String(readlink(path)))))
    elseif isdir(st)
        entries = sort!([record!(store, joinpath(path, typeof(path.path)(String(basename(child))))) for child in children(path)]; by = entry -> entry.name)
        TreeEntry(basename(path), S_IFDIR | 0o755, keep!(store.trees, entries))
    else
        TreeEntry(basename(path), S_IFREG | if iszero(filemode(st) & 0o100) 0o644 else 0o755 end, keep!(store.blobs, read(path)))
    end
end

TreeEntry(name::Union{AbstractString, Nothing}, mode::Integer, id::UInt64) = TreeEntry(String(something(name, "")), UInt16(mode), id)

Base.hash(entry::TreeEntry, h::UInt) = hash(entry.name, hash(entry.mode, hash(entry.id, h)))

function keep!(objects::Dict{UInt64}, object)
    id = hash(object)
    get!(objects, id, object)
    id
end

# Resolution

const SnapshotBase = Union{SnapshotFilesystem, ObjectHandle}

trail(fs::SnapshotFilesystem) = [(fs.root, UInt16(S_IFDIR | 0o755))]
trail(hdl::ObjectHandle) = [(hdl.id, hdl.mode)]

"""
    descend(fs::SnapshotFilesystem, from::Vector, path::PosixPath, follow::Bool) -> Vector

The objects passed through in resolving `path` from the last of `from`, each
with its mode, the last being what `path` leads to.
"""
function descend(fs::SnapshotFilesystem, from::Vector{Tuple{UInt64, UInt16}}, path::PosixPath, follow::Bool, hops::Int = 0)
    hops > MAX_SYMLINK_HOPS && throw(SystemError(String(path), Libc.ELOOP))
    passed, names = if isabsolute(path) trail(fs) else copy(from) end, components(path)
    for (index, name) in enumerate(names)
        if name == pseudoparent(PosixPath)
            length(passed) > 1 || first(first(passed)) == fs.root || throw(SystemError(String(path), Libc.EXDEV))
            length(passed) > 1 && pop!(passed)
            continue
        end
        entries = get(() -> throw(SystemError(String(path), Libc.ENOTDIR)), fs.store.trees, first(last(passed)))
        found = findfirst(entry -> entry.name == name, entries)
        isnothing(found) && throw(SystemError(String(path), Libc.ENOENT))
        entry = entries[found]
        if entry.mode & 0o170000 == S_IFLNK && (follow || index < length(names))
            passed = descend(fs, passed, PosixPath(String(copy(fs.store.blobs[entry.id]))), true, hops + 1)
        else
            push!(passed, (entry.id, entry.mode))
        end
    end
    passed
end

handle(base::SnapshotBase, path::PosixPath; follow::Bool = true, kwargs...) =
    ObjectHandle(filesystem(base), last(descend(filesystem(base), trail(base), path, follow))...)

# Operations

function Base.stat(hdl::ObjectHandle)
    size = if isdir(hdl) length(hdl.fs.store.trees[hdl.id]) else length(hdl.fs.store.blobs[hdl.id]) end
    Base.Filesystem.StatStruct("<ObjectHandle>", UInt(0), UInt(hdl.id), UInt(hdl.mode), 1, UInt(0), UInt(0), UInt(0),
                               Int64(size), Int64(512), Int64(cld(size, 512)), 0.0, 0.0, Int32(0))
end

Base.isdir(hdl::ObjectHandle) = hdl.mode & 0o170000 == S_IFDIR
Base.islink(hdl::ObjectHandle) = hdl.mode & 0o170000 == S_IFLNK

function Base.open(hdl::ObjectHandle; kwargs...)
    isdir(hdl) && throw(SystemError("open", Libc.EISDIR))
    islink(hdl) && throw(SystemError("open", Libc.ELOOP))
    IOBuffer(hdl.fs.store.blobs[hdl.id])
end

function Base.readlink(hdl::ObjectHandle)
    islink(hdl) || throw(SystemError("readlink", Libc.EINVAL))
    PosixPath(String(copy(hdl.fs.store.blobs[hdl.id])))
end

function children(hdl::ObjectHandle)
    isdir(hdl) || return
    [RelativePath(hdl, PosixPath(entry.name)) for entry in hdl.fs.store.trees[hdl.id]]
end

Base.stat(base::SnapshotBase, path::PosixPath) = orabsent(() -> stat(handle(base, path)), String(path))
Base.lstat(base::SnapshotBase, path::PosixPath) = orabsent(() -> stat(handle(base, path; follow = false)), String(path))
Base.readlink(base::SnapshotBase, path::PosixPath) = readlink(handle(base, path; follow = false))

function Base.open(base::SnapshotBase, path::PosixPath; kwargs...)
    modifies(openoptions(; kwargs...)) && unsupported("open", base, path)
    open(handle(base, path))
end

children(base::SnapshotBase, path::PosixPath) = children(handle(base, path))
