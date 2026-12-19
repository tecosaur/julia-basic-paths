using Base.Filesystem: S_IFDIR, S_IFREG, S_IFLNK

const ROOT_NODE = UInt(1)
const MAX_SYMLINK_HOPS = 40 # Linux's limit

typegroup
    """
        MemoryFilesystem <: AbstractFilesystem{MemoryFileHandle}

    An in-memory filesystem with POSIX semantics: directories, regular files
    (which may be hard-linked, sharing an inode) and symbolic links, rooted at `/`.

    Every node (directory entry) is numbered; a regular file's content is held by
    an inode numbered from the same counter, so the inode of a file is the node
    that first created it. All operations take the filesystem's lock.

    Filesystem errors are raised as `SystemError`s carrying the POSIX `errno` the
    operation would produce on a local filesystem.
    """
    mutable struct MemoryFilesystem <: AbstractFilesystem{MemoryFileHandle}
        const dirs::Dict{UInt, Vector{UInt}}
        const files::Dict{UInt, UInt}
        const symlinks::Dict{UInt, PosixPath}
        const inodes::Dict{UInt, Vector{UInt8}}
        const names::Dict{UInt, String}
        const parents::Dict{UInt, UInt}
        const modes::Dict{UInt, UInt16}
        const mtimes::Dict{UInt, Float64}
        const ctimes::Dict{UInt, Float64}
        const lock::ReentrantLock
        nextid::UInt
    end

    """
        MemoryFileHandle <: AbstractFileHandle{MemoryFilesystem}

    Handle to a node of a `MemoryFilesystem`, resolved through any symbolic links.
    """
    mutable struct MemoryFileHandle <: AbstractFileHandle{MemoryFilesystem, MemoryFileHandle}
        const fs::MemoryFilesystem
        const node::UInt
        open::Bool
    end
end

function MemoryFilesystem()
    now = time()
    MemoryFilesystem(Dict(ROOT_NODE => UInt[]), Dict{UInt, UInt}(), Dict{UInt, PosixPath}(),
                     Dict{UInt, Vector{UInt8}}(), Dict(ROOT_NODE => "/"), Dict(ROOT_NODE => ROOT_NODE),
                     Dict(ROOT_NODE => UInt16(S_IFDIR | 0o775)), Dict(ROOT_NODE => now), Dict(ROOT_NODE => now),
                     ReentrantLock(), ROOT_NODE + 1)
end

Base.show(io::IO, fs::MemoryFilesystem) =
    print(io, "MemoryFilesystem(", length(fs.dirs), " dirs, ", length(fs.files), " files, ", length(fs.symlinks), " symlinks)")

const MemoryBase = Union{MemoryFilesystem, MemoryFileHandle}

filesystem(hdl::MemoryFileHandle) = hdl.fs
Base.isopen(hdl::MemoryFileHandle) = hdl.open
Base.close(hdl::MemoryFileHandle) = (hdl.open = false; nothing)
checkopen(hdl::MemoryFileHandle) = isopen(hdl) || throw(ArgumentError("File handle is not open"))

"""
    MemoryFilepath (alias for FilePath{MemoryFilesystem, PosixPath, MemoryFileHandle})
    MemoryFilepath(fs::MemoryFilesystem, path::AbstractString)

A `PosixPath` within a particular `MemoryFilesystem`. Only absolute paths can
be resolved to a handle directly; relative paths resolve against a handle via
`RelativePath`.
"""
const MemoryFilepath = FilePath{MemoryFilesystem, PosixPath, MemoryFileHandle}

MemoryFilepath(fs::MemoryFilesystem, path::AbstractString) = FilePath(fs, PosixPath(path))

const MemoryRelpath = RelativePath{MemoryFileHandle, PosixPath}

function Base.convert(::Type{MemoryFilepath}, hdl::MemoryFileHandle)
    segments = String[]
    @lock hdl.fs.lock begin
        node = hdl.node
        while node != ROOT_NODE
            pushfirst!(segments, hdl.fs.names[node])
            node = hdl.fs.parents[node]
        end
    end
    MemoryFilepath(hdl.fs, '/' * join(segments, '/'))
end

function Base.show(io::IO, hdl::MemoryFileHandle)
    show(io, handle)
    print(io, '(')
    show(io, convert(MemoryFilepath, hdl))
    print(io, ')')
end

# Node lookup

"""
    lookup(fs::MemoryFilesystem, node::UInt, path::PlainPath, [hops::Int]) -> Union{UInt, Nothing}

Walk `path` from `node`, following symbolic links in all but the final
component, and return the node reached or `nothing` if a component is missing.

Requires `fs.lock` to be held. Throws a `SystemError` for `ENOTDIR` and `ELOOP`.
"""
function lookup(fs::MemoryFilesystem, node::UInt, path::PlainPath, hops::Int = 0)
    for segment in path
        dir = follow(fs, node, hops)
        isnothing(dir) && return
        haskey(fs.dirs, dir) || throw(SystemError("lookup", Libc.ENOTDIR))
        node = if segment == "/"
            ROOT_NODE
        elseif segment == pseudoparent(PosixPath)
            fs.parents[dir]
        elseif segment == pseudoself(PosixPath)
            dir
        else
            index = findfirst(child -> fs.names[child] == segment, fs.dirs[dir])
            isnothing(index) && return
            fs.dirs[dir][index]
        end
    end
    node
end

function follow(fs::MemoryFilesystem, node::UInt, hops::Int = 0)
    while haskey(fs.symlinks, node)
        hops < MAX_SYMLINK_HOPS || throw(SystemError("lookup", Libc.ELOOP))
        node = lookup(fs, fs.parents[node], fs.symlinks[node], hops += 1)
        isnothing(node) && return
    end
    node
end

follow(::MemoryFilesystem, ::Nothing, hops::Int = 0) = nothing

function existing(node::Union{UInt, Nothing})
    isnothing(node) && throw(SystemError("lookup", Libc.ENOENT))
    node
end

resolve(fs::MemoryFilesystem, node::UInt) = @lock fs.lock existing(follow(fs, node))

# The filesystem and the node within it that `path` is looked up from
function origin(fs::MemoryFilesystem, path::PosixPath)
    isabsolute(path) ||
        throw(ArgumentError("Cannot resolve the relative path $path from a MemoryFilesystem. Use an absolute path, or a `RelativePath` from a handle."))
    fs, ROOT_NODE
end

origin(hdl::MemoryFileHandle, ::PosixPath) = (checkopen(hdl); (hdl.fs, hdl.node))

"""
    locate(base::MemoryBase, path::PosixPath, [followlink::Bool = true]) -> UInt

The node that `path` leads to from `base`, through a final symbolic link when
`followlink` is set. Throws a `SystemError` (`ENOENT`) if there is none.
"""
function locate(base::MemoryBase, path::PosixPath, followlink::Bool = true)
    fs, start = origin(base, path)
    @lock fs.lock begin
        node = lookup(fs, start, path)
        existing(if followlink follow(fs, node) else node end)
    end
end

handle(base::MemoryBase, path::PosixPath; read::Bool = false, write::Bool = false) =
    MemoryFileHandle(first(origin(base, path)), locate(base, path), true)

# Directory entries

"""
    MemoryDirEntry

An entry of a directory of a `MemoryFilesystem`. `relpath(entry)` gives its
path relative to the root of the traversal, and `parent(entry)` its directory
likewise.
"""
struct MemoryDirEntry <: AbstractResolvable{MemoryFileHandle}
    node::UInt
    dir::MemoryFilepath
end

filesystem(entry::MemoryDirEntry) = entry.dir.fs
Base.basename(entry::MemoryDirEntry) = @lock filesystem(entry).lock filesystem(entry).names[entry.node]
relpath(entry::MemoryDirEntry) = joinpath(entry.dir, PosixPath(basename(entry)))
Base.parent(entry::MemoryDirEntry) = entry.dir
handle(entry::MemoryDirEntry; read::Bool = false, write::Bool = false) =
    MemoryFileHandle(filesystem(entry), resolve(filesystem(entry), entry.node), true)

function Base.show(io::IO, entry::MemoryDirEntry)
    print(io, "MemoryDirEntry(")
    show(io, relpath(entry))
    print(io, ')')
end

function entries(fs::MemoryFilesystem, node::UInt, dir::MemoryFilepath)
    @lock fs.lock begin
        haskey(fs.dirs, node) || return
        map(child -> MemoryDirEntry(child, dir), fs.dirs[node])
    end
end

children(fs::MemoryFilesystem, path::PosixPath) = entries(fs, locate(fs, path), MemoryFilepath(fs, pseudoself(PosixPath)))
children(hdl::MemoryFileHandle, path::PosixPath) = entries(hdl.fs, locate(hdl, path), FilePath(hdl.fs, path))
children(hdl::MemoryFileHandle) = (checkopen(hdl); entries(hdl.fs, hdl.node, MemoryFilepath(hdl.fs, pseudoself(PosixPath))))
children(entry::MemoryDirEntry) = entries(filesystem(entry), resolve(filesystem(entry), entry.node), relpath(entry))

# Stat

function statnode(fs::MemoryFilesystem, node::UInt, desc::String)
    @lock fs.lock begin
        ino = get(fs.files, node, node)
        size = if haskey(fs.files, node)
            length(fs.inodes[ino])
        elseif haskey(fs.dirs, node)
            sizeof(UInt) * length(fs.dirs[node])
        else
            ncodeunits(String(fs.symlinks[node]))
        end
        nlink = if haskey(fs.files, node) count(==(ino), values(fs.files)) else 1 end
        Base.Filesystem.StatStruct(desc, UInt(1), ino, UInt(fs.modes[node]), nlink, UInt(0), UInt(0), UInt(0),
                                   Int64(size), Int64(512), Int64(cld(size, 512)), fs.mtimes[node], fs.ctimes[node], Int32(0))
    end
end

Base.stat(hdl::MemoryFileHandle) = (checkopen(hdl); statnode(hdl.fs, hdl.node, "<MemoryFileHandle>"))
Base.stat(base::MemoryBase, path::PosixPath) = statnode(first(origin(base, path)), locate(base, path), String(path))
Base.stat(entry::MemoryDirEntry) = statnode(filesystem(entry), resolve(filesystem(entry), entry.node), "<MemoryDirEntry>")
Base.lstat(entry::MemoryDirEntry) = statnode(filesystem(entry), entry.node, "<MemoryDirEntry>")
Base.islink(entry::MemoryDirEntry) = islink(lstat(entry))

for f in (:isdir, :isfile, :isfifo, :ischardev, :isblockdev, :issocket, :filemode, :filesize, :mtime, :ctime)
    @eval (Base.$f)(entry::MemoryDirEntry) = ($f)(stat(entry))
end

# File content

"""
    MemoryFileIO <: IO

Stream over the content of a regular file of a `MemoryFilesystem`: an
`IOBuffer` over a snapshot of the content taken on open, written back to the
file's inode when a writable stream is closed.
"""
struct MemoryFileIO <: IO
    fs::MemoryFilesystem
    inode::UInt
    buffer::IOBuffer
end

for f in (:eof, :bytesavailable, :position, :isreadable, :iswritable, :isopen, :seekend, :flush)
    @eval (Base.$f)(io::MemoryFileIO) = ($f)(io.buffer)
end

Base.seek(io::MemoryFileIO, n::Integer) = (seek(io.buffer, n); io)
Base.skip(io::MemoryFileIO, n::Integer) = (skip(io.buffer, n); io)
Base.read(io::MemoryFileIO, ::Type{UInt8}) = read(io.buffer, UInt8)
Base.unsafe_read(io::MemoryFileIO, p::Ptr{UInt8}, n::UInt) = unsafe_read(io.buffer, p, n)
Base.write(io::MemoryFileIO, b::UInt8) = write(io.buffer, b)
Base.unsafe_write(io::MemoryFileIO, p::Ptr{UInt8}, n::UInt) = unsafe_write(io.buffer, p, n)

function Base.close(io::MemoryFileIO)
    isopen(io) && iswritable(io) && @lock io.fs.lock io.fs.inodes[io.inode] = take!(io.buffer)
    close(io.buffer)
end

function openio(fs::MemoryFilesystem, node::UInt, opts::NamedTuple)
    inode, content = @lock fs.lock begin
        haskey(fs.dirs, node) && throw(SystemError("open", Libc.EISDIR))
        fs.files[node], copy(fs.inodes[fs.files[node]])
    end
    MemoryFileIO(fs, inode, IOBuffer(content; read = opts.read, write = opts.write, append = opts.append, truncate = opts.truncate))
end

Base.open(hdl::MemoryFileHandle; lock::Bool = true, kwargs...) =
    (checkopen(hdl); openio(hdl.fs, hdl.node, Base.open_flags(; kwargs...)))
Base.open(entry::MemoryDirEntry; lock::Bool = true, kwargs...) =
    openio(filesystem(entry), resolve(filesystem(entry), entry.node), Base.open_flags(; kwargs...))
function Base.open(base::MemoryBase, path::PosixPath; lock::Bool = true, kwargs...)
    (fs, start), opts = origin(base, path), Base.open_flags(; kwargs...)
    node = @lock fs.lock begin
        found = follow(fs, lookup(fs, start, path))
        if !isnothing(found)
            found
        elseif opts.create
            newfile!(fs, start, path)
        else
            throw(SystemError("open", Libc.ENOENT))
        end
    end
    openio(fs, node, opts)
end

# Mutation

function Base.mkdir(base::MemoryBase, path::PosixPath; mode::Integer = 0o775)
    fs, start = origin(base, path)
    @lock fs.lock fs.dirs[newnode!(fs, start, path, S_IFDIR | mode)] = UInt[]
    nothing
end

function Base.touch(base::MemoryBase, path::PosixPath)
    fs, start = origin(base, path)
    @lock fs.lock begin
        node = follow(fs, lookup(fs, start, path))
        if isnothing(node)
            newfile!(fs, start, path)
        else
            fs.mtimes[node] = time()
        end
    end
    nothing
end

function Base.rm(base::MemoryBase, path::PosixPath; recursive::Bool = false)
    fs, start = origin(base, path)
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        node == ROOT_NODE && throw(SystemError("rm", Libc.EBUSY))
        haskey(fs.dirs, node) && !recursive && !isempty(fs.dirs[node]) &&
            throw(SystemError("rm", Libc.ENOTEMPTY))
        filter!(!=(node), fs.dirs[fs.parents[node]])
        unlink!(fs, node)
    end
    nothing
end

function Base.rename(base::MemoryBase, path::PosixPath, tobase::MemoryBase, topath::PosixPath)
    (fs, start), (tofs, tostart) = origin(base, path), origin(tobase, topath)
    fs === tofs || throw(SystemError("rename", Libc.EXDEV))
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        node == ROOT_NODE && throw(SystemError("rename", Libc.EBUSY))
        todir, toname = slot(fs, tostart, topath)
        ancestor = todir
        while ancestor != node && ancestor != ROOT_NODE
            ancestor = fs.parents[ancestor]
        end
        ancestor == node && throw(SystemError("rename", Libc.EINVAL)) # a directory cannot move beneath itself
        index = findfirst(child -> fs.names[child] == toname, fs.dirs[todir])
        if !isnothing(index)
            replaced = fs.dirs[todir][index]
            replaced == node && return
            if haskey(fs.dirs, replaced)
                haskey(fs.dirs, node) || throw(SystemError("rename", Libc.EISDIR))
                isempty(fs.dirs[replaced]) || throw(SystemError("rename", Libc.ENOTEMPTY))
            elseif haskey(fs.dirs, node)
                throw(SystemError("rename", Libc.ENOTDIR))
            end
            deleteat!(fs.dirs[todir], index)
            unlink!(fs, replaced)
        end
        filter!(!=(node), fs.dirs[fs.parents[node]])
        push!(fs.dirs[todir], node)
        fs.names[node], fs.parents[node] = toname, todir
        fs.ctimes[node] = fs.mtimes[todir] = time()
    end
    nothing
end

# Links

Base.lstat(base::MemoryBase, path::PosixPath) = statnode(first(origin(base, path)), locate(base, path, false), String(path))

function Base.symlink(target::AbstractString, base::MemoryBase, path::PosixPath)
    fs, start = origin(base, path)
    @lock fs.lock fs.symlinks[newnode!(fs, start, path, S_IFLNK | 0o777)] = PosixPath(target)
    nothing
end

function Base.hardlink(base::MemoryBase, path::PosixPath, tobase::MemoryBase, topath::PosixPath)
    (fs, start), (tofs, tostart) = origin(base, path), origin(tobase, topath)
    fs === tofs || throw(SystemError("hardlink", Libc.EXDEV))
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        haskey(fs.files, node) || throw(SystemError("hardlink", Libc.EPERM))
        fs.files[newnode!(fs, tostart, topath, fs.modes[node])] = fs.files[node]
    end
    nothing
end

# The directory node and the name within it that `path` denotes from `start`, holding `fs.lock`.
function slot(fs::MemoryFilesystem, start::UInt, path::PosixPath)
    dirpath, name = parent(path), basename(path)
    (isnothing(dirpath) || isnothing(name) || name == pseudoself(PosixPath)) && throw(SystemError("create", Libc.EEXIST))
    dir = existing(follow(fs, lookup(fs, start, dirpath)))
    haskey(fs.dirs, dir) || throw(SystemError("create", Libc.ENOTDIR))
    dir, String(name)
end

# Create the node that `path` names from `start` (whose parent must exist), holding `fs.lock`.
function newnode!(fs::MemoryFilesystem, start::UInt, path::PosixPath, mode::Integer)
    dir, name = slot(fs, start, path)
    any(child -> fs.names[child] == name, fs.dirs[dir]) && throw(SystemError("create", Libc.EEXIST))
    node = fs.nextid
    fs.nextid += 1
    push!(fs.dirs[dir], node)
    fs.names[node], fs.parents[node], fs.modes[node] = name, dir, UInt16(mode)
    fs.mtimes[node] = fs.ctimes[node] = fs.mtimes[dir] = time()
    node
end

function newfile!(fs::MemoryFilesystem, start::UInt, path::PosixPath)
    node = newnode!(fs, start, path, S_IFREG | 0o664)
    fs.files[node] = node
    fs.inodes[node] = UInt8[]
    node
end

# Drop `node` and everything beneath it from the tables; the parent's entry list is the caller's to update.
function unlink!(fs::MemoryFilesystem, node::UInt)
    foreach(child -> unlink!(fs, child), pop!(fs.dirs, node, UInt[]))
    ino = pop!(fs.files, node, nothing)
    isnothing(ino) || ino in values(fs.files) || delete!(fs.inodes, ino)
    delete!(fs.symlinks, node)
    foreach(table -> delete!(table, node), (fs.names, fs.parents, fs.modes, fs.mtimes, fs.ctimes))
end
