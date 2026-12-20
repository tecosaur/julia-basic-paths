using Base.Filesystem: S_IFDIR, S_IFREG, S_IFLNK

const ROOT_NODE = UInt(1)
const MAX_SYMLINK_HOPS = 40 # Linux's limit

typegroup
    """
        MemoryFilesystem <: AbstractFilesystem{MemoryFileHandle}

    An in-memory filesystem with POSIX semantics: directories, regular files
    (which may be hard-linked, sharing an inode) and symbolic links, rooted at `/`.

    Every node (directory entry) is numbered, and is its own inode unless it is a
    regular file, whose inode is the node that first created it. Content, mode and
    times belong to the inode. All operations take the filesystem's lock.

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

# A handle or entry outlives its node when that is removed
function live(fs::MemoryFilesystem, node::UInt)
    haskey(fs.names, node) || throw(SystemError("lookup", ESTALE))
    node
end

inode(fs::MemoryFilesystem, node::UInt) = get(fs.files, node, node)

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

handle(base::MemoryBase, path::PosixPath; read::Bool = false, write::Bool = false, follow::Bool = true) =
    MemoryFileHandle(first(origin(base, path)), locate(base, path, follow), true)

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
        haskey(fs.dirs, live(fs, node)) || return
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
        ino = inode(fs, live(fs, node))
        size = if haskey(fs.files, node)
            length(fs.inodes[ino])
        elseif haskey(fs.dirs, node)
            sizeof(UInt) * length(fs.dirs[node])
        else
            ncodeunits(String(fs.symlinks[node]))
        end
        nlink = if haskey(fs.files, node) count(==(ino), values(fs.files)) else 1 end
        Base.Filesystem.StatStruct(desc, UInt(1), ino, UInt(fs.modes[ino]), nlink, UInt(0), UInt(0), UInt(0),
                                   Int64(size), Int64(512), Int64(cld(size, 512)), fs.mtimes[ino], fs.ctimes[ino], Int32(0))
    end
end

Base.stat(hdl::MemoryFileHandle) = (checkopen(hdl); statnode(hdl.fs, hdl.node, "<MemoryFileHandle>"))
# The `stat` of what `path` leads to from `base`, through a final symbolic link when `followlink` is set
function statpath(base::MemoryBase, path::PosixPath, followlink::Bool)
    (fs, start), desc = origin(base, path), String(path)
    orabsent(desc) do
        @lock fs.lock begin
            found = lookup(fs, start, path)
            node = if followlink follow(fs, found) else found end
            if isnothing(node) absent(desc) else statnode(fs, node, desc) end
        end
    end
end

Base.stat(base::MemoryBase, path::PosixPath) = statpath(base, path, true)
Base.stat(entry::MemoryDirEntry) = statnode(filesystem(entry), resolve(filesystem(entry), entry.node), "<MemoryDirEntry>")
Base.lstat(entry::MemoryDirEntry) = statnode(filesystem(entry), entry.node, "<MemoryDirEntry>")
Base.islink(entry::MemoryDirEntry) = islink(lstat(entry))

for f in (:isdir, :isfile, :isfifo, :ischardev, :isblockdev, :issocket, :filemode, :filesize, :mtime, :ctime)
    @eval (Base.$f)(entry::MemoryDirEntry) = ($f)(stat(entry))
end

# There are no users, so access is the owner's
for (f, bit) in ((:isreadable, 0x04), (:iswritable, 0x02), (:isexecutable, 0x01))
    @eval Base.$f(entry::MemoryDirEntry) = !iszero(uperm(stat(entry)) & $bit)
end

# File content

"""
    MemoryFileIO <: IO

Stream over the content of a regular file of a `MemoryFilesystem`. Every stream
of a file reads and writes the same bytes, which outlive the file's removal for
as long as a stream holds them.
"""
mutable struct MemoryFileIO <: IO
    const fs::MemoryFilesystem
    const inode::UInt
    const content::Vector{UInt8}
    const readable::Bool
    const writable::Bool
    const append::Bool
    position::Int
    open::Bool
end

Base.isopen(io::MemoryFileIO) = io.open
Base.close(io::MemoryFileIO) = (io.open = false; nothing)
Base.isreadable(io::MemoryFileIO) = io.open && io.readable
Base.iswritable(io::MemoryFileIO) = io.open && io.writable
Base.flush(::MemoryFileIO) = nothing

Base.filesize(io::MemoryFileIO) = @lock io.fs.lock length(io.content)
Base.position(io::MemoryFileIO) = io.position
Base.seek(io::MemoryFileIO, n::Integer) = (io.position = clamp(n, 0, filesize(io)); io)
Base.seekend(io::MemoryFileIO) = seek(io, filesize(io))
Base.skip(io::MemoryFileIO, n::Integer) = seek(io, io.position + n)
Base.bytesavailable(io::MemoryFileIO) = max(0, filesize(io) - io.position)
Base.eof(io::MemoryFileIO) = iszero(bytesavailable(io))

function Base.unsafe_read(io::MemoryFileIO, dest::Ptr{UInt8}, n::UInt)
    isreadable(io) || throw(ArgumentError("read failed, MemoryFileIO is not readable"))
    count = @lock io.fs.lock begin
        count = min(n, bytesavailable(io))
        GC.@preserve io unsafe_copyto!(dest, pointer(io.content, io.position + 1), count)
        io.position += count
        count
    end
    count < n && throw(EOFError())
    nothing
end

function Base.unsafe_write(io::MemoryFileIO, src::Ptr{UInt8}, n::UInt)
    iswritable(io) || throw(ArgumentError("write failed, MemoryFileIO is not writeable"))
    @lock io.fs.lock begin
        start = if io.append length(io.content) else min(io.position, length(io.content)) end
        length(io.content) < start + n && resize!(io.content, start + n)
        GC.@preserve io unsafe_copyto!(pointer(io.content, start + 1), src, n)
        io.position = start + n
        modified!(io.fs, io.inode)
    end
    Int(n)
end

Base.read(io::MemoryFileIO, ::Type{UInt8}) = (byte = Ref{UInt8}(); unsafe_read(io, byte, 1); byte[])
Base.write(io::MemoryFileIO, byte::UInt8) = write(io, Ref(byte))
Base.readavailable(io::MemoryFileIO) = read(io)

function Base.readbytes!(io::MemoryFileIO, bytes::Vector{UInt8}, nb::Integer = length(bytes))
    @lock io.fs.lock begin
        count = min(nb, bytesavailable(io))
        length(bytes) < count && resize!(bytes, count)
        GC.@preserve bytes unsafe_read(io, pointer(bytes), count)
        count
    end
end

# Nothing but its open streams remains of a file whose last link is removed
modified!(fs::MemoryFilesystem, inode::UInt) = haskey(fs.mtimes, inode) && (fs.mtimes[inode] = time())

function openio(fs::MemoryFilesystem, node::UInt, opts::NamedTuple, created::Bool = false)
    @lock fs.lock begin
        haskey(fs.dirs, live(fs, node)) && throw(SystemError("open", Libc.EISDIR))
        ino = get(() -> throw(SystemError("open", Libc.ELOOP)), fs.files, node) # a symbolic link, unfollowed
        allowed = created || (!opts.read || !iszero(fs.modes[ino] & 0o400)) && (!modifies(opts) || !iszero(fs.modes[ino] & 0o200))
        allowed || throw(SystemError("open", Libc.EACCES))
        content = fs.inodes[ino]
        opts.truncate && (empty!(content); modified!(fs, ino))
        MemoryFileIO(fs, ino, content, opts.read, opts.write, opts.append, 0, true)
    end
end

Base.open(hdl::MemoryFileHandle; kwargs...) = (checkopen(hdl); openio(hdl.fs, hdl.node, openoptions(; kwargs...)))
Base.open(entry::MemoryDirEntry; kwargs...) =
    openio(filesystem(entry), resolve(filesystem(entry), entry.node), openoptions(; kwargs...))

function Base.open(base::MemoryBase, path::PosixPath; mode::Integer = 0o664, exclusive::Bool = false, kwargs...)
    (fs, start), opts = origin(base, path), openoptions(; kwargs...)
    @lock fs.lock begin
        found = follow(fs, lookup(fs, start, path))
        isnothing(found) || !exclusive || throw(SystemError("open", Libc.EEXIST))
        isnothing(found) || return openio(fs, found, opts)
        opts.create || throw(SystemError("open", Libc.ENOENT))
        openio(fs, newfile!(fs, start, path, mode), opts, true)
    end
end

function Base.truncate(io::MemoryFileIO, size::Integer)
    iswritable(io) || throw(ArgumentError("truncate failed, MemoryFileIO is not writeable"))
    @lock io.fs.lock begin
        grown = length(io.content) + 1:size
        resize!(io.content, size)
        io.content[grown] .= 0x00
        modified!(io.fs, io.inode)
    end
    io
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
            modified!(fs, inode(fs, node))
        end
    end
    nothing
end

removetree(base::MemoryBase, path::PosixPath) = rm(base, path; recursive = true)

function Base.rm(base::MemoryBase, path::PosixPath; recursive::Bool = false)
    fs, start = origin(base, path)
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        node == ROOT_NODE && throw(SystemError("rm", Libc.EBUSY))
        haskey(fs.dirs, node) && !recursive && !isempty(fs.dirs[node]) &&
            throw(SystemError("rm", Libc.ENOTEMPTY))
        detach!(fs, node)
        unlink!(fs, node)
    end
    nothing
end

function Base.rename(base::MemoryBase, path::PosixPath, tobase::MemoryBase, topath::PosixPath; replace::Bool = true)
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
            replace || throw(SystemError("rename", Libc.EEXIST))
            replaced = fs.dirs[todir][index]
            replaced == node && return
            if haskey(fs.dirs, replaced)
                haskey(fs.dirs, node) || throw(SystemError("rename", Libc.EISDIR))
                isempty(fs.dirs[replaced]) || throw(SystemError("rename", Libc.ENOTEMPTY))
            elseif haskey(fs.dirs, node)
                throw(SystemError("rename", Libc.ENOTDIR))
            end
            detach!(fs, replaced)
            unlink!(fs, replaced)
        end
        detach!(fs, node)
        push!(fs.dirs[todir], node)
        fs.names[node], fs.parents[node] = toname, todir
        fs.ctimes[inode(fs, node)] = fs.mtimes[todir] = time()
    end
    nothing
end

# Metadata

function setmode!(fs::MemoryFilesystem, node::UInt, mode::Integer)
    @lock fs.lock begin
        ino = inode(fs, live(fs, node))
        fs.modes[ino] = fs.modes[ino] & 0o170000 | mode & 0o7777
        fs.ctimes[ino] = time()
    end
    nothing
end

settime!(fs::MemoryFilesystem, node::UInt, mtime::Real) = (@lock fs.lock fs.mtimes[inode(fs, live(fs, node))] = mtime; nothing)

Base.chmod(base::MemoryBase, path::PosixPath, mode::Integer) = setmode!(first(origin(base, path)), locate(base, path), mode)
Base.chmod(hdl::MemoryFileHandle, mode::Integer) = (checkopen(hdl); setmode!(hdl.fs, hdl.node, mode))
utime(base::MemoryBase, path::PosixPath, atime::Real, mtime::Real) = settime!(first(origin(base, path)), locate(base, path), mtime)
utime(hdl::MemoryFileHandle, atime::Real, mtime::Real) = (checkopen(hdl); settime!(hdl.fs, hdl.node, mtime))

# Links

Base.lstat(base::MemoryBase, path::PosixPath) = statpath(base, path, false)

function Base.symlink(target::AbstractString, base::MemoryBase, path::PosixPath)
    fs, start = origin(base, path)
    @lock fs.lock fs.symlinks[newnode!(fs, start, path, S_IFLNK | 0o777)] = PosixPath(target)
    nothing
end

Base.readlink(base::MemoryBase, path::PosixPath) = linktarget(first(origin(base, path)), locate(base, path, false))
Base.readlink(hdl::MemoryFileHandle) = (checkopen(hdl); linktarget(hdl.fs, hdl.node))

linktarget(fs::MemoryFilesystem, node::UInt) =
    @lock fs.lock String(get(() -> throw(SystemError("readlink", Libc.EINVAL)), fs.symlinks, live(fs, node)))

function Base.hardlink(base::MemoryBase, path::PosixPath, tobase::MemoryBase, topath::PosixPath)
    (fs, start), (tofs, tostart) = origin(base, path), origin(tobase, topath)
    fs === tofs || throw(SystemError("hardlink", Libc.EXDEV))
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        haskey(fs.files, node) || throw(SystemError("hardlink", Libc.EPERM))
        fs.files[newnode!(fs, tostart, topath)] = fs.files[node]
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

# Enter `path` from `start` (whose parent must exist) into its directory, holding `fs.lock`.
function newnode!(fs::MemoryFilesystem, start::UInt, path::PosixPath)
    dir, name = slot(fs, start, path)
    any(child -> fs.names[child] == name, fs.dirs[dir]) && throw(SystemError("create", Libc.EEXIST))
    node = fs.nextid
    fs.nextid += 1
    push!(fs.dirs[dir], node)
    fs.names[node], fs.parents[node] = name, dir
    fs.mtimes[dir] = time()
    node
end

function newnode!(fs::MemoryFilesystem, start::UInt, path::PosixPath, mode::Integer)
    node = newnode!(fs, start, path)
    fs.modes[node] = UInt16(mode)
    fs.mtimes[node] = fs.ctimes[node] = time()
    node
end

function newfile!(fs::MemoryFilesystem, start::UInt, path::PosixPath, mode::Integer = 0o664)
    link = lookup(fs, start, path)
    isnothing(link) || return newfile!(fs, fs.parents[link], fs.symlinks[link], mode) # a dangling link: create its target
    node = newnode!(fs, start, path, S_IFREG | mode & 0o7777)
    fs.files[node] = node
    fs.inodes[node] = UInt8[]
    node
end

function detach!(fs::MemoryFilesystem, node::UInt)
    dir = fs.parents[node]
    filter!(!=(node), fs.dirs[dir])
    fs.mtimes[dir] = time()
end

# Drop `node` and everything beneath it from the tables, having detached it.
function unlink!(fs::MemoryFilesystem, node::UInt)
    foreach(child -> unlink!(fs, child), get(fs.dirs, node, ()))
    ino = inode(fs, node)
    foreach(table -> delete!(table, node), (fs.dirs, fs.files, fs.symlinks, fs.names, fs.parents))
    ino in values(fs.files) || foreach(table -> delete!(table, ino), (fs.inodes, fs.modes, fs.mtimes, fs.ctimes))
end
