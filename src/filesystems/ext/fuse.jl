"""
Serving a filesystem to the kernel, in the FUSE protocol of `linux/fuse.h`.
"""
module FUSE

using Base.Filesystem: S_IFMT, S_IFREG
using ..Paths: AbstractFilesystem, AbstractFileHandle, PlainPath, Unhandleable, ActualPath, LocalFilepath, SystemFailure, posixstat, root, handle, children, utime, ESTALE

const FUSE_MAJOR = 7
const FUSE_MINOR = 31
const FUSE_ROOT = UInt64(1)
const INIT_FLAGS = UInt32(1) << 0 | UInt32(1) << 3 | UInt32(1) << 5 # asynchronous reads, truncation on opening, writes of over a page
const MAX_WRITE = 128 * 1024
const NAME_MAX = 255

struct InHeader
    len::UInt32
    opcode::UInt32
    unique::UInt64
    nodeid::UInt64
    uid::UInt32
    gid::UInt32
    pid::UInt32
    extlen::UInt16
    padding::UInt16
end

struct OutHeader
    len::UInt32
    error::Int32
    unique::UInt64
end

struct Attr
    ino::UInt64
    size::UInt64
    blocks::UInt64
    atime::UInt64
    mtime::UInt64
    ctime::UInt64
    atimensec::UInt32
    mtimensec::UInt32
    ctimensec::UInt32
    mode::UInt32
    nlink::UInt32
    uid::UInt32
    gid::UInt32
    rdev::UInt32
    blksize::UInt32
    flags::UInt32
end

struct EntryOut
    nodeid::UInt64
    generation::UInt64
    entryvalid::UInt64
    attrvalid::UInt64
    entryvalidnsec::UInt32
    attrvalidnsec::UInt32
    attr::Attr
end

struct AttrOut
    attrvalid::UInt64
    attrvalidnsec::UInt32
    dummy::UInt32
    attr::Attr
end

struct OpenOut
    fh::UInt64
    flags::UInt32
    backing::Int32
end

struct ReadIn
    fh::UInt64
    offset::UInt64
    size::UInt32
end

struct WriteIn
    fh::UInt64
    offset::UInt64
    size::UInt32
    writeflags::UInt32
    lockowner::UInt64
    flags::UInt32
    padding::UInt32
end

struct InitIn
    major::UInt32
    minor::UInt32
    readahead::UInt32
    flags::UInt32
end

struct InitOut
    major::UInt32
    minor::UInt32
    readahead::UInt32
    flags::UInt32
    background::UInt16
    congestion::UInt16
    maxwrite::UInt32
    timegran::UInt32
    unused::NTuple{9, UInt32}
end

struct StatfsOut
    blocks::UInt64
    bfree::UInt64
    bavail::UInt64
    files::UInt64
    ffree::UInt64
    bsize::UInt32
    namelen::UInt32
    frsize::UInt32
    unused::NTuple{7, UInt32}
end

struct SetattrIn
    valid::UInt32
    padding::UInt32
    fh::UInt64
    size::UInt64
    lockowner::UInt64
    atime::UInt64
    mtime::UInt64
    ctime::UInt64
    atimensec::UInt32
    mtimensec::UInt32
    ctimensec::UInt32
    mode::UInt32
    unused::UInt32
    uid::UInt32
    gid::UInt32
end

struct CreateIn
    flags::UInt32
    mode::UInt32
    umask::UInt32
    openflags::UInt32
end

struct ForgetOne
    nodeid::UInt64
    lookups::UInt64
end

struct Dirent
    ino::UInt64
    next::UInt64
    namelen::UInt32
    kind::UInt32
end

# The mount

mutable struct Node{H}
    const handle::H
    const identity::Tuple{UInt, UInt}
    lookups::UInt64
end

"""
    Mount

A directory of a filesystem being served at a mountpoint. `close` unmounts it.

The kernel refers to what it has looked up by number, each of which stands for
a handle here, taken without following symbolic links and kept until the kernel
forgets it.
"""
mutable struct Mount{H <: AbstractFileHandle, P <: PlainPath{Unhandleable}}
    const fd::RawFD
    const mountpoint::LocalFilepath
    const nodes::Dict{UInt64, Node{H}}
    const ids::Dict{Tuple{UInt, UInt}, UInt64}
    const streams::Dict{UInt64, IO}
    const listings::Dict{UInt64, Vector{UInt8}}
    const scratch::Vector{UInt8}
    const done::Base.Event
    nextid::UInt64
end

Base.show(io::IO, mount::Mount) = print(io, "Mount(", repr(mount.mountpoint), ", ", length(mount.nodes), " nodes)")

"""
    mount(root::Union{Path, AbstractFilesystem}, mountpoint::LocalFilepath) -> Mount

Serve the directory `root`, or the whole of a filesystem, at the existing,
empty directory `mountpoint` through FUSE, until the `Mount` that is returned
is `close`d.

Hard links cannot be made through a mount: the kernel asks for one of what it
holds a reference to, and the interface makes them only of a path.

Requests are answered one at a time, on a thread that the mount has to itself.
A blocking call into the mountpoint from this process can still wait on itself,
should the garbage collector come to wait on the caller: use another process.
"""
function mount(root::ActualPath, mountpoint::LocalFilepath)
    isdir(root) || throw(ArgumentError("Cannot mount $root, which is not a directory"))
    Mount(root, fusedevice(mountpoint), mountpoint)
end

mount(fs::AbstractFilesystem, mountpoint::LocalFilepath) = mount(root(fs), mountpoint)

function Base.close(mount::Mount)
    ismount(mount.mountpoint) && run(`fusermount3 -u -- $(mount.mountpoint)`)
    wait(mount)
end

"""
    wait(mount::Mount)

Wait until `mount` is no longer served, as once it is unmounted.
"""
Base.wait(mount::Mount) = wait(mount.done)

# A mount is served by a thread of its own, which can wait on the kernel without holding up any task
const STARTING = Channel{Mount}(Inf)

# Logging waits on the event loop, which the thread of a mount is not one that runs: a task of the scheduler's logs for it
report(message::String, err, backtrace) = Threads.@spawn @error message exception = (err, backtrace)

function served(::Ptr{Cvoid})
    mount = take!(STARTING)
    try
        serve(mount)
    catch err
        report("Failed to serve the mount at $(mount.mountpoint)", err, catch_backtrace())
    finally
        notify(mount.done)
    end
    C_NULL
end

function Mount(root::ActualPath, fd::RawFD, mountpoint::LocalFilepath)
    hdl, thread, entry = handle(root), Ref{Culong}(), @cfunction(served, Ptr{Cvoid}, (Ptr{Cvoid},))
    mount = Mount{typeof(hdl), typeof(root.path)}(fd, mountpoint, Dict(FUSE_ROOT => Node(hdl, (UInt(0), UInt(0)), UInt64(1))),
                                                  Dict{Tuple{UInt, UInt}, UInt64}(), Dict{UInt64, IO}(), Dict{UInt64, Vector{UInt8}}(),
                                                  Vector{UInt8}(undef, MAX_WRITE), Base.Event(), FUSE_ROOT + 1)
    put!(STARTING, mount)
    failure = @ccall pthread_create(thread::Ref{Culong}, C_NULL::Ptr{Cvoid}, entry::Ptr{Cvoid}, C_NULL::Ptr{Cvoid})::Cint
    iszero(failure) || throw(SystemError("pthread_create", failure))
    @ccall pthread_detach(thread[]::Culong)::Cint
    mount
end

# The mount helper opens `/dev/fuse` and mounts it, with the privilege to, and passes the descriptor back over a socket

const AF_UNIX, SOCK_STREAM, SOCK_CLOEXEC, SOL_SOCKET, SCM_RIGHTS = 1, 1, 0x80000, 1, 1

struct IOVec
    base::Ptr{UInt8}
    len::Csize_t
end

struct MsgHdr
    name::Ptr{Cvoid}
    namelen::UInt32
    iov::Ptr{IOVec}
    iovlen::Csize_t
    control::Ptr{UInt8}
    controllen::Csize_t
    flags::Cint
end

function fusedevice(mountpoint::LocalFilepath)
    sockets = zeros(Cint, 2)
    (@ccall socketpair(AF_UNIX::Cint, (SOCK_STREAM | SOCK_CLOEXEC)::Cint, 0::Cint, sockets::Ptr{Cint})::Cint) < 0 &&
        throw(SystemError("socketpair"))
    ours, theirs = RawFD(sockets[1]), RawFD(sockets[2])
    try
        run(addenv(`fusermount3 -o nosuid,nodev,fsname=Paths -- $mountpoint`, "_FUSE_COMMFD" => "3"), devnull, stderr, stderr, theirs)
        receivedescriptor(ours)
    finally
        @ccall close(ours::RawFD)::Cint
        @ccall close(theirs::RawFD)::Cint
    end
end

function receivedescriptor(socket::RawFD)
    byte, control = zeros(UInt8, 1), zeros(UInt8, 24) # a `cmsghdr` and one descriptor
    iov = Ref(IOVec(pointer(byte), 1))
    GC.@preserve byte control iov begin
        msg = Ref(MsgHdr(C_NULL, 0, Base.unsafe_convert(Ptr{IOVec}, iov), 1, pointer(control), length(control), 0))
        (@ccall recvmsg(socket::RawFD, msg::Ref{MsgHdr}, 0::Cint)::Cssize_t) < 0 && throw(SystemError("recvmsg"))
    end
    level, kind, fd = reinterpret(Cint, control[9:20])
    (level, kind) == (SOL_SOCKET, SCM_RIGHTS) || error("fusermount3 did not pass back a descriptor for the mount")
    RawFD(fd)
end

# Requests and replies

function serve(mount::Mount)
    buf = Vector{UInt8}(undef, MAX_WRITE + 4096)
    try
        while true
            n = @ccall gc_safe = true read(mount.fd::RawFD, buf::Ptr{UInt8}, length(buf)::Csize_t)::Cssize_t
            if n > 0
                answer(mount, load(InHeader, buf), view(buf, sizeof(InHeader) + 1:n))
            elseif iszero(n) || Libc.errno() == Libc.ENODEV # unmounted
                return
            elseif Libc.errno() ∉ (Libc.EINTR, Libc.EAGAIN, Libc.ENOENT)
                throw(SystemError("read"))
            end
        end
    finally
        @ccall close(mount.fd::RawFD)::Cint
        foreach(close, values(mount.streams))
        foreach(node -> close(node.handle), values(mount.nodes))
    end
end

load(::Type{T}, bytes::AbstractVector{UInt8}, offset::Integer = 0) where {T} =
    GC.@preserve bytes unsafe_load(Ptr{T}(pointer(bytes, offset + 1)))

# The `T` that `bytes` begin with, and what follows it
peel(::Type{T}, bytes::AbstractVector{UInt8}) where {T} = load(T, bytes), view(bytes, sizeof(T) + 1:length(bytes))

function reply(mount::Mount, unique::UInt64, errno::Integer, data::Ptr{UInt8} = Ptr{UInt8}(0), len::Integer = 0)
    header = Ref(OutHeader(sizeof(OutHeader) + len, -errno, unique))
    GC.@preserve header begin
        parts = Ref((IOVec(Base.unsafe_convert(Ptr{OutHeader}, header), sizeof(OutHeader)), IOVec(data, len)))
        @ccall writev(mount.fd::RawFD, parts::Ref{NTuple{2, IOVec}}, 2::Cint)::Cssize_t # may fail only if the asker has gone
    end
end

"""
What an operation returns when the kernel expects no reply to its request.
"""
struct Unanswered end

"""
What an operation returns to refuse a request with `errno`, in place of throwing.
"""
struct Failure
    errno::Int32
end

respond(::Mount, ::UInt64, ::Unanswered) = nothing
respond(mount::Mount, unique::UInt64, failure::Failure) = reply(mount, unique, failure.errno)
respond(mount::Mount, unique::UInt64, ::Nothing) = reply(mount, unique, 0)
respond(mount::Mount, unique::UInt64, bytes::Union{String, StridedVector{UInt8}}) =
    GC.@preserve bytes reply(mount, unique, 0, pointer(bytes), sizeof(bytes))

function respond(mount::Mount, unique::UInt64, record::T) where {T}
    held = Ref(record)
    GC.@preserve held reply(mount, unique, 0, Ptr{UInt8}(Base.unsafe_convert(Ptr{T}, held)), sizeof(T))
end

function answer(mount::Mount, request::InHeader, body::AbstractVector{UInt8})
    try
        perform(mount, request, body)
    catch err
        err isa SystemFailure && return reply(mount, request.unique, err.errnum)
        err isa ArgumentError && return reply(mount, request.unique, Libc.EINVAL)
        reply(mount, request.unique, Libc.EIO)
        report("Failed to answer FUSE request $(request.opcode)", err, catch_backtrace())
    end
end

# Nodes

node(mount::Mount, id::UInt64) = get(() -> throw(SystemError("node", ESTALE)), mount.nodes, id)

name(::Mount{H, P}, body::AbstractVector{UInt8}) where {H, P} =
    P(String(body[1:something(findfirst(iszero, body), length(body) + 1) - 1]))

function seconds(time::Float64)
    whole = floor(time)
    UInt64(max(whole, 0)), round(UInt32, (time - whole) * 1e9)
end

function attributes(st::Base.Filesystem.StatStruct, id::UInt64)
    (msecs, mnsecs), (csecs, cnsecs) = seconds(st.mtime), seconds(st.ctime)
    Attr(id, st.size, st.blocks, msecs, msecs, csecs, mnsecs, mnsecs, cnsecs, st.mode, max(st.nlink, 1), st.uid, st.gid, st.rdev % UInt32, st.blksize, 0)
end

identified(st::Base.Filesystem.StatStruct) = UInt(st.device), UInt(st.inode)

# The number the kernel is to know `hdl` by: that of what it has already looked up, where the filesystem tells files apart
function remember!(mount::Mount, hdl::AbstractFileHandle, st::Base.Filesystem.StatStruct)
    identity = identified(st)
    id = get(mount.ids, identity, nothing)
    if !isnothing(id)
        close(hdl)
        mount.nodes[id].lookups += 1
        return id
    end
    id = mount.nextid
    mount.nextid += 1
    mount.nodes[id] = Node(hdl, identity, UInt64(1))
    iszero(st.inode) || (mount.ids[identity] = id)
    id
end

function forget!(mount::Mount, id::UInt64, lookups::UInt64)
    found = get(mount.nodes, id, nothing)
    (isnothing(found) || id == FUSE_ROOT) && return
    found.lookups -= min(lookups, found.lookups)
    iszero(found.lookups) || return
    close(found.handle)
    delete!(mount.nodes, id)
    get(mount.ids, found.identity, nothing) == id && delete!(mount.ids, found.identity)
end

function register!(mount::Mount, table::Dict{UInt64}, value)
    fh = mount.nextid
    mount.nextid += 1
    table[fh] = value
    OpenOut(fh, 0, 0)
end

# Operations

function initialise(::Mount, ::UInt64, body)
    theirs = load(InitIn, body)
    theirs.major == FUSE_MAJOR || throw(SystemError("init", Libc.EPROTO))
    InitOut(FUSE_MAJOR, min(theirs.minor, FUSE_MINOR), theirs.readahead, theirs.flags & INIT_FLAGS, 0, 0, MAX_WRITE, 1, ntuple(Returns(UInt32(0)), 9))
end

# The record that the kernel is answered from, of the entry `name` of the directory `parent`, unfollowed
linkstatus(mount::Mount, parent::UInt64, name::PlainPath) = posixstat(lstat(node(mount, parent).handle, name), String(name))

# What the kernel is told of the entry `name` of the directory `parent`, which it then holds a reference to. What a
# handle is already held to, as to most of what is looked up again, is known by its `lstat` alone.
function entered(mount::Mount, parent::UInt64, name::PlainPath, st::Base.Filesystem.StatStruct = linkstatus(mount, parent, name))
    id = get(mount.ids, identified(st), nothing)
    if isnothing(id)
        hdl = handle(node(mount, parent).handle, name; follow = false)
        st = posixstat(stat(hdl), "")
        id = remember!(mount, hdl, st)
    else
        mount.nodes[id].lookups += 1
    end
    EntryOut(id, 0, 0, 0, 0, 0, attributes(st, id))
end

# Much of what is looked up is not there, which is told without an error, for one costs far more to raise than to return
function lookup(mount::Mount, parent::UInt64, body)
    entryname = name(mount, body)
    st = linkstatus(mount, parent, entryname)
    if ispath(st) entered(mount, parent, entryname, st) else Failure(Libc.ENOENT) end
end

forget(mount::Mount, id::UInt64, body) = (forget!(mount, id, load(UInt64, body)); Unanswered())

function batchforget(mount::Mount, ::UInt64, body)
    for index in 0:load(UInt32, body) - 1
        one = load(ForgetOne, body, 8 + index * sizeof(ForgetOne))
        forget!(mount, one.nodeid, one.lookups)
    end
    Unanswered()
end

getattr(mount::Mount, id::UInt64, body) = AttrOut(0, 0, 0, attributes(posixstat(stat(node(mount, id).handle), ""), id))

readtarget(mount::Mount, id::UInt64, body) = String(readlink(node(mount, id).handle))

const O_ACCMODE, O_WRONLY, O_EXCL, O_TRUNC, O_APPEND = 0x3, 0x1, 0x80, 0x200, 0x400

# The keyword arguments to `open` that the flags of `open(2)` amount to
function opening(flags::UInt32)
    access = flags & O_ACCMODE
    (read = access != O_WRONLY, write = !iszero(access), truncate = !iszero(flags & O_TRUNC), append = !iszero(flags & O_APPEND))
end

openfile(mount::Mount, id::UInt64, body) =
    register!(mount, mount.streams, open(node(mount, id).handle; opening(load(UInt32, body))..., create = false))

function readfile(mount::Mount, ::UInt64, body)
    request = load(ReadIn, body)
    io = mount.streams[request.fh]
    seek(io, request.offset)
    view(mount.scratch, 1:readbytes!(io, mount.scratch, request.size))
end

function writefile(mount::Mount, ::UInt64, body)
    request, data = peel(WriteIn, body)
    io = mount.streams[request.fh]
    seek(io, request.offset)
    written = write(io, view(data, 1:request.size))
    flush(io) # others are to see what was written, as they would of a file of the kernel's
    (UInt32(written), UInt32(0))
end

release(mount::Mount, ::UInt64, body) = (close(pop!(mount.streams, load(UInt64, body))); nothing)

flushfile(mount::Mount, ::UInt64, body) = (flush(mount.streams[load(UInt64, body)]); nothing)

const DT_UNKNOWN, DT_DIR, DT_REG, DT_LNK = UInt32(0), UInt32(4), UInt32(8), UInt32(10)
const UNKNOWN_INODE = UInt64(0xffffffff)

# A listing is held as the records the kernel is to be given, each ending with the offset of the next. They are
# laid out in the mount's scratch space and kept as a copy of what was used of it, so that only that is allocated.
function opendir(mount::Mount, id::UInt64, body)
    entries = children(node(mount, id).handle)
    isnothing(entries) && throw(SystemError("opendir", Libc.ENOTDIR))
    records, used = mount.scratch, 0
    for entry in entries
        entryname = String(basename(entry))
        kind = if islink(entry) DT_LNK elseif isfile(entry) DT_REG elseif isdir(entry) DT_DIR else DT_UNKNOWN end
        named = used + sizeof(Dirent) + ncodeunits(entryname)
        next = cld(named, 8) * 8
        length(records) < next && resize!(records, 2next)
        GC.@preserve records entryname begin
            unsafe_store!(Ptr{Dirent}(pointer(records, used + 1)), Dirent(UNKNOWN_INODE, next, ncodeunits(entryname), kind))
            unsafe_copyto!(pointer(records, used + sizeof(Dirent) + 1), pointer(entryname), ncodeunits(entryname))
        end
        fill!(view(records, named + 1:next), 0x00)
        used = next
    end
    register!(mount, mount.listings, records[1:used])
end

function listdir(mount::Mount, ::UInt64, body)
    request = load(ReadIn, body)
    listing, stop = mount.listings[request.fh], Int(request.offset)
    while stop < length(listing)
        next = Int(load(UInt64, listing, stop + 8))
        next - request.offset > request.size && break
        stop = next
    end
    view(listing, request.offset + 1:stop)
end

releasedir(mount::Mount, ::UInt64, body) = (delete!(mount.listings, load(UInt64, body)); nothing)

statfs(::Mount, ::UInt64, body) = StatfsOut(0, 0, 0, 0, 0, 4096, NAME_MAX, 4096, ntuple(Returns(UInt32(0)), 7))

# Changes

function names(mount::Mount{H, P}, body::AbstractVector{UInt8}) where {H, P}
    first, second = split(String(body[1:findlast(iszero, body) - 1]), '\0')
    P(String(first)), P(String(second))
end

function makedirectory(mount::Mount, parent::UInt64, body)
    (mode, umask), rest = peel(NTuple{2, UInt32}, body)
    entryname = name(mount, rest)
    mkdir(node(mount, parent).handle, entryname; mode = mode & ~umask)
    entered(mount, parent, entryname)
end

function makelink(mount::Mount, parent::UInt64, body)
    entryname, target = names(mount, body)
    symlink(target, node(mount, parent).handle, entryname)
    entered(mount, parent, entryname)
end

function create(mount::Mount, parent::UInt64, body)
    request, rest = peel(CreateIn, body)
    entryname = name(mount, rest)
    io = open(node(mount, parent).handle, entryname; opening(request.flags)..., create = true,
              exclusive = !iszero(request.flags & O_EXCL), mode = request.mode & ~request.umask & 0o7777)
    entered(mount, parent, entryname), register!(mount, mount.streams, io)
end

function makenode(mount::Mount, parent::UInt64, body)
    (mode, _, umask, _), rest = peel(NTuple{4, UInt32}, body)
    mode & S_IFMT == S_IFREG || throw(SystemError("mknod", Libc.EPERM))
    entryname = name(mount, rest)
    close(open(node(mount, parent).handle, entryname; write = true, create = true, exclusive = true, mode = mode & ~umask & 0o7777))
    entered(mount, parent, entryname)
end

# `rm` removes either: the kernel asks for one or the other, and is to be refused the wrong one
function remove(mount::Mount, parent::UInt64, body, directory::Bool)
    dir, entryname = node(mount, parent).handle, name(mount, body)
    isdir(lstat(dir, entryname)) == directory || throw(SystemError("remove", if directory Libc.ENOTDIR else Libc.EISDIR end))
    rm(dir, entryname)
end

unlink(mount::Mount, parent::UInt64, body) = remove(mount, parent, body, false)
removedirectory(mount::Mount, parent::UInt64, body) = remove(mount, parent, body, true)

const RENAME_NOREPLACE = UInt32(1)

function move(mount::Mount, parent::UInt64, to::UInt64, body, flags::UInt32)
    iszero(flags & ~RENAME_NOREPLACE) || throw(SystemError("rename", Libc.EINVAL))
    from, toname = names(mount, body)
    Base.rename(node(mount, parent).handle, from, node(mount, to).handle, toname; replace = iszero(flags))
end

rename(mount::Mount, parent::UInt64, body) = move(mount, parent, peel(UInt64, body)..., UInt32(0))

function rename2(mount::Mount, parent::UInt64, body)
    (to, flags, _), names = peel(Tuple{UInt64, UInt32, UInt32}, body)
    move(mount, parent, to, names, flags)
end

const FATTR = (mode = 1 << 0, uid = 1 << 1, gid = 1 << 2, size = 1 << 3, atime = 1 << 4, mtime = 1 << 5, fh = 1 << 6, atimenow = 1 << 7, mtimenow = 1 << 8)

function setattr(mount::Mount, id::UInt64, body)
    request, hdl = load(SetattrIn, body), node(mount, id).handle
    wants(field) = !iszero(request.valid & field)
    wants(FATTR.mode) && chmod(hdl, request.mode & 0o7777)
    if wants(FATTR.uid | FATTR.gid)
        chown(hdl, if wants(FATTR.uid) request.uid else -1 end, if wants(FATTR.gid) request.gid else -1 end)
    end
    if wants(FATTR.size)
        if wants(FATTR.fh) truncate(mount.streams[request.fh], request.size) else truncate(hdl, request.size) end
    end
    if wants(FATTR.atime | FATTR.mtime)
        kept = mtime(stat(hdl))
        moment(set, now, secs, nsecs) = if !wants(set) kept elseif wants(now) time() else secs + nsecs / 1e9 end
        utime(hdl, moment(FATTR.atime, FATTR.atimenow, request.atime, request.atimensec), moment(FATTR.mtime, FATTR.mtimenow, request.mtime, request.mtimensec))
    end
    getattr(mount, id, body)
end

const OPERATIONS = (
    1 => lookup,
    2 => forget,
    3 => getattr,
    4 => setattr,
    5 => readtarget,
    6 => makelink,
    8 => makenode,
    9 => makedirectory,
    10 => unlink,
    11 => removedirectory,
    12 => rename,
    14 => openfile,
    15 => readfile,
    16 => writefile,
    17 => statfs,
    18 => release,
    20 => flushfile,
    25 => flushfile,
    26 => initialise,
    27 => opendir,
    28 => listdir,
    29 => releasedir,
    30 => Returns(nothing), # syncing a directory
    35 => create,
    36 => Returns(Unanswered()), # an interrupt, of what has been answered by the time it is read
    38 => Returns(nothing), # the end of the mount
    42 => batchforget,
    45 => rename2,
)

# A branch for each operation, so that each is called, and what it returns replied with, as the type that it is
@eval function perform(mount::Mount, request::InHeader, body::AbstractVector{UInt8})
    $(foldr(OPERATIONS; init = :(reply(mount, request.unique, Libc.ENOSYS))) do (opcode, operation), otherwise
        :(if request.opcode == $opcode
              respond(mount, request.unique, $operation(mount, request.nodeid, body))
          else
              $otherwise
          end)
    end)
end

end
