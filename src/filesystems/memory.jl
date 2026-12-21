using Base.Filesystem: S_IFMT, S_IFDIR, S_IFREG, S_IFLNK

const MAX_SYMLINK_HOPS = 40 # Linux's limit

const MEMORY_BLOCK = 1 << 18
const MEMORY_SPARE = 256 # blocks, so 64 MiB

"""
    Blocks

The bytes of a file, held `MEMORY_BLOCK` at a time but for the last of them, so
that a file grows without what it already holds being moved.

A block that a file gives up goes to the `spare` blocks of its filesystem, of
which up to `MEMORY_SPARE` are kept, and a file that grows takes from them: a
block's worth of memory is costly to come by afresh. `streams` counts the
streams open on the file, which hold its bytes past its removal.
"""
mutable struct Blocks
    const blocks::Vector{Vector{UInt8}}
    const spare::Vector{Vector{UInt8}}
    streams::Int
end

function Base.length(content::Blocks)
    isempty(content.blocks) && return 0
    (length(content.blocks) - 1) * MEMORY_BLOCK + length(last(content.blocks))
end

# Have `content` hold `size` bytes, of which any beyond what it held are yet to be given a value
function reblock!(content::Blocks, size::Integer)
    (; blocks, spare), count = content, cld(size, MEMORY_BLOCK)
    # A block after the first is of a file that grew, and has room for all that a block may hold: such are what is spared
    while length(blocks) > count
        block = pop!(blocks)
        isempty(blocks) || length(spare) >= MEMORY_SPARE || push!(spare, block)
    end
    for index in max(length(blocks), 1):count
        wanted = min(MEMORY_BLOCK, size - (index - 1) * MEMORY_BLOCK)
        if index > length(blocks)
            push!(blocks, if index == 1 UInt8[] elseif isempty(spare) sizehint!(UInt8[], MEMORY_BLOCK) else pop!(spare) end)
        end
        resize!(blocks[index], wanted)
    end
    content
end

# Growth is filled with zeros
function Base.resize!(content::Blocks, size::Integer)
    held = length(content)
    reblock!(content, size)
    size > held && eachrun((run, count, _) -> Libc.memset(run, 0x00, count), content, held, size - held)
    content
end

# Call `f` with a pointer to each run of the `n` bytes from `start` that a block holds, its length, and how many come before it
function eachrun(f::F, content::Blocks, start::Integer, n::Integer) where {F}
    done = 0
    while done < n
        index, within = divrem(start + done, MEMORY_BLOCK)
        block, count = content.blocks[index + 1], min(n - done, MEMORY_BLOCK - within)
        GC.@preserve block f(pointer(block, within + 1), count, done)
        done += count
    end
end

typegroup
    """
        Inode

    What a file, directory or symbolic link is, apart from where it is: its
    `content`, which is the bytes of a file, the entries of a directory by name,
    or the target of a link, with its mode and times. The hard `links` to a file
    share one.
    """
    mutable struct Inode
        const number::UInt
        const content::Union{Blocks, Dict{String, Node}, PosixPath}
        mode::UInt16
        mtime::Float64
        ctime::Float64
        links::Int
    end

    """
        Node

    An entry of a directory: an [`Inode`](@ref) under a `name` in its `parent`.
    The root is its own parent. A node that has been removed is no longer `live`,
    which is how a handle or entry that outlasts it tells.
    """
    mutable struct Node
        const inode::Inode
        name::String
        parent::Node
        live::Bool
        Node(inode::Inode, name::String, parent::Node) = new(inode, name, parent, true)
        Node(inode::Inode, name::String) = (root = new(inode, name); root.parent = root; root.live = true; root)
    end

    """
        MemoryFilesystem <: AbstractFilesystem{MemoryFileHandle}

    An in-memory filesystem with POSIX semantics: directories, regular files
    (which may be hard-linked) and symbolic links, rooted at `/`.

    It is a tree of [`Node`](@ref)s from its `root`, each naming an
    [`Inode`](@ref). All operations take the filesystem's lock.

    Filesystem errors are raised as `SystemError`s carrying the POSIX `errno` the
    operation would produce on a local filesystem.
    """
    mutable struct MemoryFilesystem <: AbstractFilesystem{MemoryFileHandle}
        const root::Node
        const spare::Vector{Vector{UInt8}}
        const lock::ReentrantLock
        made::UInt
    end

    """
        MemoryFileHandle <: AbstractFileHandle{MemoryFilesystem}

    Handle to a node of a `MemoryFilesystem`, resolved through any symbolic links.
    """
    mutable struct MemoryFileHandle <: AbstractFileHandle{MemoryFilesystem, MemoryFileHandle}
        const fs::MemoryFilesystem
        const node::Node
        open::Bool
    end
end

Inode(number::Integer, content, mode::Integer) = (now = time(); Inode(number, content, mode, now, now, 1))

MemoryFilesystem() = MemoryFilesystem(Node(Inode(1, Dict{String, Node}(), S_IFDIR | 0o775), "/"), Vector{UInt8}[], ReentrantLock(), 1)

isdirectory(node::Node) = node.inode.content isa Dict{String, Node}

# The entries of `dir`, which is known to be a directory
members(dir::Node) = dir.inode.content::Dict{String, Node}

# How many directories, files and symbolic links there are from `node` down
function census(node::Node)
    content = node.inode.content
    content isa Blocks && return 0, 1, 0
    content isa PosixPath && return 0, 0, 1
    mapreduce(census, (counted, more) -> map(+, counted, more), values(content); init = (1, 0, 0))
end

function Base.show(io::IO, fs::MemoryFilesystem)
    dirs, files, symlinks = @lock fs.lock census(fs.root)
    print(io, "MemoryFilesystem(", dirs, " dirs, ", files, " files, ", symlinks, " symlinks)")
end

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
        while node !== node.parent
            pushfirst!(segments, node.name)
            node = node.parent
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
    lookup(fs::MemoryFilesystem, node::Node, path::PlainPath, [hops::Int]) -> Union{Node, Nothing}

Walk `path` from `node`, following symbolic links in all but the final
component, and return the node reached or `nothing` if a component is missing.

Requires `fs.lock` to be held. Throws a `SystemError` for `ENOTDIR` and `ELOOP`.
"""
function lookup(fs::MemoryFilesystem, node::Node, path::PlainPath, hops::Int = 0)
    for segment in path
        dir = follow(fs, node, hops)
        isnothing(dir) && return
        isdirectory(dir) || throw(SystemError("lookup", Libc.ENOTDIR))
        node = if segment == "/"
            fs.root
        elseif segment == pseudoparent(PosixPath)
            dir.parent
        elseif segment == pseudoself(PosixPath)
            dir
        else
            get(members(dir), segment, nothing)
        end
        isnothing(node) && return
    end
    node
end

function follow(fs::MemoryFilesystem, node::Node, hops::Int = 0)
    while true
        target = node.inode.content
        target isa PosixPath || return node
        hops < MAX_SYMLINK_HOPS || throw(SystemError("lookup", Libc.ELOOP))
        node = lookup(fs, node.parent, target, hops += 1)
        isnothing(node) && return
    end
end

follow(::MemoryFilesystem, ::Nothing, hops::Int = 0) = nothing

# What `path` leads to from `start`, through a final symbolic link when `followlink` is set, holding `fs.lock`
function reach(fs::MemoryFilesystem, start::Node, path::PlainPath, followlink::Bool = true)
    node = lookup(fs, start, path)
    if followlink follow(fs, node) else node end
end

function existing(node::Union{Node, Nothing})
    isnothing(node) && throw(SystemError("lookup", Libc.ENOENT))
    node
end

# A handle or entry outlives its node when that is removed
function live(node::Node)
    node.live || throw(SystemError("lookup", ESTALE))
    node
end

resolve(fs::MemoryFilesystem, node::Node) = @lock fs.lock existing(follow(fs, node))

# The filesystem and the node within it that `path` is looked up from
function origin(fs::MemoryFilesystem, path::PosixPath)
    isabsolute(path) ||
        throw(ArgumentError("Cannot resolve the relative path $path from a MemoryFilesystem. Use an absolute path, or a `RelativePath` from a handle."))
    fs, fs.root
end

origin(hdl::MemoryFileHandle, ::PosixPath) = (checkopen(hdl); (hdl.fs, hdl.node))

"""
    locate(base::MemoryBase, path::PosixPath, [followlink::Bool = true]) -> Node

The node that `path` leads to from `base`, through a final symbolic link when
`followlink` is set. Throws a `SystemError` (`ENOENT`) if there is none.
"""
function locate(base::MemoryBase, path::PosixPath, followlink::Bool = true)
    fs, start = origin(base, path)
    @lock fs.lock existing(reach(fs, start, path, followlink))
end

handle(base::MemoryBase, path::PosixPath; read::Bool = false, write::Bool = false, follow::Bool = true) =
    MemoryFileHandle(first(origin(base, path)), locate(base, path, follow), true)

# Directory entries

"""
    MemoryDirEntry

An entry of a directory of a `MemoryFilesystem`, as it was named when listed.
`parent(entry)` is that directory and `joinpath(entry)` the entry's own path,
each absolute or from the handle that the listing began from.
"""
struct MemoryDirEntry <: AbstractResolvable{MemoryFileHandle}
    node::Node
    name::String
    dir::Union{MemoryFilepath, RelativePath{MemoryFileHandle, PosixPath}}
end

filesystem(entry::MemoryDirEntry) = filesystem(base(entry.dir))
Base.basename(entry::MemoryDirEntry) = entry.name
Base.parent(entry::MemoryDirEntry) = entry.dir
Base.joinpath(entry::MemoryDirEntry, rest::PosixPath...) = joinpath(entry.dir, PosixPath(entry.name), rest...)
handle(entry::MemoryDirEntry; read::Bool = false, write::Bool = false) =
    MemoryFileHandle(filesystem(entry), resolve(filesystem(entry), entry.node), true)

function Base.show(io::IO, entry::MemoryDirEntry)
    print(io, "MemoryDirEntry(")
    show(io, FilePath(filesystem(entry), joinpath(entry).path))
    print(io, ')')
end

function entries(fs::MemoryFilesystem, node::Node, dir::Union{MemoryFilepath, RelativePath{MemoryFileHandle, PosixPath}})
    @lock fs.lock begin
        isdirectory(live(node)) || return
        [MemoryDirEntry(child, name, dir) for (name, child) in members(node)]
    end
end

children(fs::MemoryFilesystem, path::PosixPath) = entries(fs, locate(fs, path), FilePath(fs, path))
children(hdl::MemoryFileHandle, path::PosixPath) = entries(hdl.fs, locate(hdl, path), RelativePath(hdl, path))
children(hdl::MemoryFileHandle) = (checkopen(hdl); entries(hdl.fs, hdl.node, RelativePath(hdl, PosixPath(pseudoself(PosixPath)))))
children(entry::MemoryDirEntry) = entries(filesystem(entry), resolve(filesystem(entry), entry.node), joinpath(entry))

# Stat

function statnode(fs::MemoryFilesystem, node::Node, desc::String)
    @lock fs.lock begin
        (; number, content, mode, mtime, ctime, links) = live(node).inode
        size = if content isa Blocks length(content) elseif content isa PosixPath ncodeunits(String(content)) else sizeof(UInt) * length(content) end
        Base.Filesystem.StatStruct(desc, UInt(1), number, UInt(mode), links, UInt(0), UInt(0), UInt(0),
                                   Int64(size), Int64(512), Int64(cld(size, 512)), mtime, ctime, Int32(0))
    end
end

# The `stat` of what `path` leads to from `base`, through a final symbolic link when `followlink` is set
function statpath(base::MemoryBase, path::PosixPath, followlink::Bool)
    (fs, start), desc = origin(base, path), String(path)
    orabsent(desc) do
        @lock fs.lock begin
            node = reach(fs, start, path, followlink)
            if isnothing(node) absent(desc) else statnode(fs, node, desc) end
        end
    end
end

Base.stat(hdl::MemoryFileHandle) = (checkopen(hdl); statnode(hdl.fs, hdl.node, "<MemoryFileHandle>"))
Base.stat(base::MemoryBase, path::PosixPath) = statpath(base, path, true)
Base.stat(entry::MemoryDirEntry) = statnode(filesystem(entry), resolve(filesystem(entry), entry.node), "<MemoryDirEntry>")
Base.lstat(entry::MemoryDirEntry) = statnode(filesystem(entry), entry.node, "<MemoryDirEntry>")
Base.islink(entry::MemoryDirEntry) = entry.node.inode.content isa PosixPath
listedkind(entry::MemoryDirEntry) = entry.node.inode.mode & S_IFMT

# What an inode is, it is for as long as it lasts, so an entry tells its kind without a `stat`, and only a link is followed to
for (f, Content) in ((:isdir, Dict{String, Node}), (:isfile, Blocks))
    @eval function Base.$f(entry::MemoryDirEntry)
        islink(entry) || return entry.node.inode.content isa $Content
        target = @lock filesystem(entry).lock follow(filesystem(entry), entry.node)
        !isnothing(target) && target.inode.content isa $Content
    end
end

for f in (:isfifo, :ischardev, :isblockdev, :issocket, :filemode, :filesize, :mtime, :ctime)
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
    const inode::Inode
    const content::Blocks
    const readable::Bool
    const writable::Bool
    const append::Bool
    position::Int
    open::Bool
end

Base.isopen(io::MemoryFileIO) = io.open
Base.isreadable(io::MemoryFileIO) = io.open && io.readable
Base.iswritable(io::MemoryFileIO) = io.open && io.writable
Base.flush(::MemoryFileIO) = nothing

# A file that is no more gives up its blocks once the last stream on it closes
function Base.close(io::MemoryFileIO)
    io.open || return
    io.open = false
    @lock io.fs.lock begin
        io.content.streams -= 1
        iszero(io.content.streams) && iszero(io.inode.links) && reblock!(io.content, 0)
    end
    nothing
end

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
        eachrun((run, size, before) -> unsafe_copyto!(dest + before, run, size), io.content, io.position, count)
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
        length(io.content) < start + n && reblock!(io.content, start + n) # what is grown by is all written to
        eachrun((run, size, before) -> unsafe_copyto!(run, src + before, size), io.content, start, n)
        io.position = start + n
        modified!(io.inode)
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

modified!(inode::Inode) = inode.mtime = time()

function openio(fs::MemoryFilesystem, node::Node, opts::NamedTuple, created::Bool = false)
    @lock fs.lock begin
        inode = live(node).inode
        content = inode.content
        content isa Dict && throw(SystemError("open", Libc.EISDIR))
        content isa Blocks || throw(SystemError("open", Libc.ELOOP)) # a symbolic link, unfollowed
        allowed = created || (!opts.read || !iszero(inode.mode & 0o400)) && (!modifies(opts) || !iszero(inode.mode & 0o200))
        allowed || throw(SystemError("open", Libc.EACCES))
        opts.truncate && (resize!(content, 0); modified!(inode))
        content.streams += 1
        MemoryFileIO(fs, inode, content, opts.read, opts.write, opts.append, 0, true)
    end
end

Base.open(hdl::MemoryFileHandle; kwargs...) = (checkopen(hdl); openio(hdl.fs, hdl.node, openoptions(; kwargs...)))
Base.open(entry::MemoryDirEntry; kwargs...) =
    openio(filesystem(entry), resolve(filesystem(entry), entry.node), openoptions(; kwargs...))

function Base.open(base::MemoryBase, path::PosixPath; mode::Integer = 0o664, exclusive::Bool = false, kwargs...)
    (fs, start), opts = origin(base, path), openoptions(; kwargs...)
    @lock fs.lock begin
        found = reach(fs, start, path)
        isnothing(found) || !exclusive || throw(SystemError("open", Libc.EEXIST))
        isnothing(found) || return openio(fs, found, opts)
        opts.create || throw(SystemError("open", Libc.ENOENT))
        openio(fs, newfile!(fs, start, path, mode), opts, true)
    end
end

function Base.truncate(io::MemoryFileIO, size::Integer)
    iswritable(io) || throw(ArgumentError("truncate failed, MemoryFileIO is not writeable"))
    @lock io.fs.lock begin
        resize!(io.content, size)
        modified!(io.inode)
    end
    io
end

# Mutation

function Base.mkdir(base::MemoryBase, path::PosixPath; mode::Integer = 0o775)
    fs, start = origin(base, path)
    @lock fs.lock create!(fs, start, path, Dict{String, Node}(), S_IFDIR | mode)
    nothing
end

function Base.touch(base::MemoryBase, path::PosixPath)
    fs, start = origin(base, path)
    @lock fs.lock begin
        node = reach(fs, start, path)
        if isnothing(node)
            newfile!(fs, start, path)
        else
            modified!(node.inode)
        end
    end
    nothing
end

removetree(base::MemoryBase, path::PosixPath) = rm(base, path; recursive = true)

function Base.rm(base::MemoryBase, path::PosixPath; recursive::Bool = false)
    fs, start = origin(base, path)
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        node === fs.root && throw(SystemError("rm", Libc.EBUSY))
        isdirectory(node) && !recursive && !isempty(members(node)) && throw(SystemError("rm", Libc.ENOTEMPTY))
        detach!(node)
        drop!(node)
    end
    nothing
end

function Base.rename(base::MemoryBase, path::PosixPath, tobase::MemoryBase, topath::PosixPath; replace::Bool = true)
    (fs, start), (tofs, tostart) = origin(base, path), origin(tobase, topath)
    fs === tofs || throw(SystemError("rename", Libc.EXDEV))
    @lock fs.lock begin
        node = existing(lookup(fs, start, path))
        node === fs.root && throw(SystemError("rename", Libc.EBUSY))
        todir, toname = slot(fs, tostart, topath)
        ancestor = todir
        while ancestor !== node && ancestor !== fs.root
            ancestor = ancestor.parent
        end
        ancestor === node && throw(SystemError("rename", Libc.EINVAL)) # a directory cannot move beneath itself
        replaced = get(members(todir), toname, nothing)
        if !isnothing(replaced)
            replace || throw(SystemError("rename", Libc.EEXIST))
            replaced === node && return
            if isdirectory(replaced)
                isdirectory(node) || throw(SystemError("rename", Libc.EISDIR))
                isempty(members(replaced)) || throw(SystemError("rename", Libc.ENOTEMPTY))
            elseif isdirectory(node)
                throw(SystemError("rename", Libc.ENOTDIR))
            end
            detach!(replaced)
            drop!(replaced)
        end
        detach!(node)
        members(todir)[toname] = node
        node.name, node.parent = toname, todir
        node.inode.ctime = todir.inode.mtime = time()
    end
    nothing
end

# Metadata

function setmode!(fs::MemoryFilesystem, node::Node, mode::Integer)
    @lock fs.lock begin
        inode = live(node).inode
        inode.mode = inode.mode & 0o170000 | mode & 0o7777
        inode.ctime = time()
    end
    nothing
end

settime!(fs::MemoryFilesystem, node::Node, mtime::Real) = (@lock fs.lock live(node).inode.mtime = mtime; nothing)

Base.chmod(base::MemoryBase, path::PosixPath, mode::Integer) = setmode!(first(origin(base, path)), locate(base, path), mode)
Base.chmod(hdl::MemoryFileHandle, mode::Integer) = (checkopen(hdl); setmode!(hdl.fs, hdl.node, mode))
utime(base::MemoryBase, path::PosixPath, atime::Real, mtime::Real) = settime!(first(origin(base, path)), locate(base, path), mtime)
utime(hdl::MemoryFileHandle, atime::Real, mtime::Real) = (checkopen(hdl); settime!(hdl.fs, hdl.node, mtime))

# Links

Base.lstat(base::MemoryBase, path::PosixPath) = statpath(base, path, false)

function Base.symlink(target::PosixPath, base::MemoryBase, path::PosixPath)
    fs, start = origin(base, path)
    @lock fs.lock create!(fs, start, path, target, S_IFLNK | 0o777)
    nothing
end

Base.readlink(base::MemoryBase, path::PosixPath) = linktarget(first(origin(base, path)), locate(base, path, false))
Base.readlink(hdl::MemoryFileHandle) = (checkopen(hdl); linktarget(hdl.fs, hdl.node))

function linktarget(fs::MemoryFilesystem, node::Node)
    target = @lock fs.lock live(node).inode.content
    target isa PosixPath || throw(SystemError("readlink", Libc.EINVAL))
    target
end

function Base.hardlink(base::MemoryBase, path::PosixPath, tobase::MemoryBase, topath::PosixPath)
    (fs, start), (tofs, tostart) = origin(base, path), origin(tobase, topath)
    fs === tofs || throw(SystemError("hardlink", Libc.EXDEV))
    @lock fs.lock begin
        (; inode) = existing(lookup(fs, start, path))
        inode.content isa Blocks || throw(SystemError("hardlink", Libc.EPERM))
        link!(fs, tostart, topath, inode)
        inode.links += 1
    end
    nothing
end

# Making and unmaking nodes, all holding `fs.lock`

# The directory and the name within it that `path` denotes from `start`
function slot(fs::MemoryFilesystem, start::Node, path::PosixPath)
    dirpath, name = parent(path), basename(path)
    (isnothing(dirpath) || isnothing(name) || name == pseudoself(PosixPath)) && throw(SystemError("create", Libc.EEXIST))
    dir = existing(reach(fs, start, dirpath))
    isdirectory(dir) || throw(SystemError("create", Libc.ENOTDIR))
    dir, String(name)
end

# Enter `inode` at `path` from `start`, whose directory must exist and hold nothing of that name
function link!(fs::MemoryFilesystem, start::Node, path::PosixPath, inode::Inode)
    dir, name = slot(fs, start, path)
    haskey(members(dir), name) && throw(SystemError("create", Libc.EEXIST))
    dir.inode.mtime = time()
    members(dir)[name] = Node(inode, name, dir)
end

# Enter something new, of `content` and `mode`, at `path` from `start`
create!(fs::MemoryFilesystem, start::Node, path::PosixPath, content, mode::Integer) =
    link!(fs, start, path, Inode(fs.made += 1, content, mode))

function newfile!(fs::MemoryFilesystem, start::Node, path::PosixPath, mode::Integer = 0o664)
    link = lookup(fs, start, path)
    isnothing(link) || return newfile!(fs, link.parent, link.inode.content::PosixPath, mode) # a dangling link: create its target
    create!(fs, start, path, Blocks(Vector{UInt8}[], fs.spare, 0), S_IFREG | mode & 0o7777)
end

# Take `node` out of its directory
function detach!(node::Node)
    delete!(members(node.parent), node.name)
    node.parent.inode.mtime = time()
end

# `node`, having been detached, is no more, nor is anything beneath it. The last link to a file gives up the file's
# blocks, unless streams are open on it, which then do so as the last of them closes.
function drop!(node::Node)
    (; inode) = node
    node.live = false
    inode.links -= 1
    content = inode.content
    content isa Dict && foreach(drop!, values(content))
    content isa Blocks && iszero(inode.links) && iszero(content.streams) && reblock!(content, 0)
    nothing
end
