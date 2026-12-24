# The kinds of file, as the bits of a POSIX mode
const S_IFMT, S_IFIFO, S_IFCHR, S_IFDIR = 0o170000, 0o010000, 0o020000, 0o040000
const S_IFBLK, S_IFREG, S_IFLNK, S_IFSOCK = 0o060000, 0o100000, 0o120000, 0o140000

"""
    AbstractFilesystem{H}

Abstract type for filesystems, each of which names the type `H` of the handles
it resolves paths to.

A filesystem and its handle type refer to each other, and so must be declared
together in a `typegroup`:

```julia
typegroup
    struct MyFilesystem <: AbstractFilesystem{MyHandle} end
    struct MyHandle <: AbstractFileHandle{MyFilesystem, MyHandle}
        # ...
    end
end
```

Paths within a filesystem are [`FilePath`](@ref)s; a filesystem does not define
a path type of its own.
"""
abstract type AbstractFilesystem{H} end # `H` cannot be bounded: a `typegroup` has not resolved it yet (`FilePath` checks it)

"""
    pathtype(::Type{<:AbstractFilesystem}) -> Type{<:AbstractPath}
    pathtype(x)

The type of pure path that names what is within a filesystem: `PosixPath`,
unless the filesystem says otherwise by a method for its type. A filesystem, a
handle of one and anything that resolves to such a handle answer by it, and a
path answers with the type of the pure path it holds.
"""
pathtype(::Type{<:AbstractFilesystem}) = PosixPath
pathtype(fs::AbstractFilesystem) = pathtype(typeof(fs))

"""
    AbstractFileHandle{F<:AbstractFilesystem} <: AbstractHandle

Abstract type for file handles associated with a specific filesystem.

An `AbstractFileHandle{F}` represent an authoritative reference to a resource on
the filesystem `F`.

# Extended help

## AbstractFilesystem Interface

The interface has five parts, of which only the first is required. Each is
implemented for a `base` and a pure `path` beneath it, where `base` is either
the filesystem itself (resolving `path` as the filesystem would, from its root)
or a handle to a directory within it (resolving the relative `path` from there).
A [`FilePath`](@ref) (a filesystem and a path) and a [`RelativePath`](@ref) (a
handle and a path) gain every operation from these, each with a single call.

An operation that a filesystem does not implement throws an
[`UnsupportedOperation`](@ref): `EROFS` if the filesystem [`isreadonly`](@ref),
and `EOPNOTSUPP` otherwise. A filesystem reports its own failures with
[`MissingPath`](@ref), [`ExistingPath`](@ref) and [`PermissionDenied`](@ref),
and any other with a `SystemError` of the `errno` that fits.

### Reading

```julia
handle(base, path; read, write, follow) :: AbstractFileHandle
stat(base, path)                :: AbstractStatus
open(base, path; lock, read)    :: IO
children(base, path)            :: Union{Nothing, Pair{<:AbstractFileHandle}}
```

`children` gives a handle to the directory and what is within it, as
`dir => items`, or `nothing` if `path` does not lead to a directory. Each item
is a name, or `name => kind` where the listing tells what kind of thing it is,
as the type bits of a mode (`S_IFDIR` and the like). `children(path)` makes an
[`Entry`](@ref) of each.

`stat` gives an [`AbstractStatus`](@ref): a [`PosixStat`](@ref) where the
filesystem keeps the record of a POSIX one, or a [`FileStatus`](@ref). `stat`
of a path that leads nowhere is not an error: it gives a status that is not
`ispath`, as [`absent`](@ref) or `FileStatus(:absent)` makes.

along with the operations on a handle itself:

```julia
filesystem(::AbstractFileHandle) :: AbstractFilesystem
stat(::AbstractFileHandle)       :: AbstractStatus
open(::AbstractFileHandle; lock) :: IO
```

A stream that `open` gives begins at the start of the file, and goes on being of
it once the handle is closed. Streams from a handle that was taken to `read` or
`write` may share a position, so use one of them at a time.

A handle is whatever authoritative reference the filesystem has to a resource:
a descriptor, an object ID, a key. `handle` may verify that the resource exists,
or leave that to be found at first use. Where a handle holds something to
release, it also implements `isopen` and `close`.

A filesystem with nothing more than a path to refer to a resource by can name
[`PathHandle`](@ref) as its handle type. It then implements only `stat`, `open`
and `children` for itself and a path.

From these come `read`, and for a handle the predicates and accessors that are
derived from `stat`:

```julia
ispath, isdir, isfile, isfifo, issocket, ischardev, isblockdev,
filemode, filesize, mtime, ctime, uperm, gperm, operm,
issetuid, issetgid, issticky
```

as do `isreadable`, `iswritable` and `isexecutable`, which are read from the
permissions of the owner unless the filesystem can ask what is in fact allowed.

### Creating

```julia
open(base, path; write, create, truncate, mode, exclusive) :: IO
mkdir(base, path; mode)
rm(base, path; recursive)
```

From these come `write`, `cp`, `mkpath` and the removal of a whole directory.
This is as much as many stores allow: files written and removed whole. A
filesystem with a cheaper way than through these to copy a file within itself,
or to remove a directory and all within it, also implements [`copyfile`](@ref)
or `removetree`.

### Modifying

```julia
open(base, path; write, append) :: IO # within an existing file
rename(base, path, tobase, topath; replace)
touch(base, path)
```

From `rename` comes `mv`, which copies and then removes where it cannot rename,
and from `open` comes `truncate`.

##```julia
chmod(base, path, mode)
chown(base, path, owner, group)
utime(base, path, atime, mtime) # in seconds since the epoch
```

each also of a handle itself, as `chmod(handle, mode)`.

### Links

```julia
lstat(base, path) :: AbstractStatus # of a symbolic link, not its target
symlink(base, path, text::String)
linktext(base, path) :: String
hardlink(base, path, tobase, topath)
hardlink(handle, tobase, topath) # another name for the file that a handle is of
```

A symbolic link holds text, which is kept as it is given: a `..` after a name
in it leads to the parent of wherever that name leads, which a path cannot
say. A handle taken with `follow = false` refers to a symbolic link itself
where `path` leads to one, and implements `linktext`.

From these come `islink`, `readlink` and `realpath`. A handle that can tell
where it is also implements

```julia
pathof(handle) :: Union{FilePath, Nothing} # nothing once it has been removed
```

Without them, `lstat` is `stat`. Like `stat`,
`lstat` of a path that leads nowhere is not an error.

### Variation between filesystems

Code written against this interface should not assume more than it promises.
Directories may be implicit, existing only as the prefix of what they contain:
`mkdir` may then do nothing, and an empty directory may not be representable.
`children` may be unsupported. `rename` is atomic, but for a filesystem that says
it is not, as a [`CopyOnWriteFilesystem`](@ref) does.

A handle refers to a resource in whatever way its filesystem has. One that is a
descriptor goes on referring to a file that is renamed, and to one that is
removed for as long as it is held; a [`PathHandle`](@ref) refers to whatever is
at its path when it is used.
"""
abstract type AbstractFileHandle{F, H} <: AbstractHandle{H} end # `F` cannot be bounded: a filesystem may name a handle of itself

pathtype(::Type{<:AbstractFileHandle{F}}) where {F} = pathtype(F)
pathtype(::AbstractResolvable{H}) where {H <: AbstractFileHandle} = pathtype(H)

# API generics

isabsolute(::AbstractFileHandle) = true

const FilesystemBase = Union{AbstractFilesystem, AbstractFileHandle}

# Status

"""
    AbstractStatus

Abstract type of what a filesystem tells of a path: what `stat` and `lstat`
give, for a filesystem that does not keep the record of a POSIX one.

A subtype gives `filemode(st)`, the kind and permissions as the bits of a POSIX
mode and zero where nothing is there, with `filesize(st)` and `mtime(st)`. The
tests of kind (`isdir`, `isfile`, `islink` and the rest), `ispath` and the
permissions come from the mode. `ctime(st)` is `mtime(st)` unless it is given,
and [`fileid(st)`](@ref) is `nothing`.

[`PosixStat`](@ref) is the full record of a POSIX filesystem, which the local
filesystem gives. [`FileStatus`](@ref) is a status of the kind, size and time
alone.
"""
abstract type AbstractStatus end

Base.ispath(st::AbstractStatus) = !iszero(filemode(st) & S_IFMT)
Base.ctime(st::AbstractStatus) = mtime(st)

const KINDS = (:isdir => S_IFDIR, :isfile => S_IFREG, :islink => S_IFLNK, :isfifo => S_IFIFO, :issocket => S_IFSOCK,
               :ischardev => S_IFCHR, :isblockdev => S_IFBLK)

for (f, kind) in KINDS
    @eval Base.$f(st::AbstractStatus) = filemode(st) & S_IFMT == $kind
end

for (f, shift) in ((:uperm, 6), (:gperm, 3), (:operm, 0))
    @eval Base.$f(st::AbstractStatus) = UInt8(filemode(st) >> $shift & 0x07)
end

for (f, bit) in ((:issetuid, 0o4000), (:issetgid, 0o2000), (:issticky, 0o1000))
    @eval Base.$f(st::AbstractStatus) = !iszero(filemode(st) & $bit)
end

function Base.show(io::IO, st::AbstractStatus)
    kind = if !ispath(st) "absent" elseif isfile(st) "file" elseif isdir(st) "directory" elseif islink(st) "link" else "special" end
    print(io, nameof(typeof(st)), '(', kind)
    ispath(st) && print(io, ", ", filesize(st), " bytes, mode 0o", string(filemode(st) & 0o7777; base = 8, pad = 3))
    print(io, ')')
end

"""
    fileid(st) -> Union{Nothing, Tuple{UInt, UInt}}

What tells the file that `st` is of from every other: its device and inode,
or `nothing` where the filesystem does not number its files.
"""
fileid(::AbstractStatus) = nothing

Base.samefile(a::AbstractStatus, b::AbstractStatus) = !isnothing(fileid(a)) && fileid(a) == fileid(b)

const STATUS_KINDS = (file = (S_IFREG, 0o644), directory = (S_IFDIR, 0o755), link = (S_IFLNK, 0o777), absent = (0x0000, 0o000))

"""
    FileStatus(kind::Symbol; size = 0, mtime = 0.0, permissions) <: AbstractStatus

The status of a `:file`, a `:directory` or a `:link` of `size` bytes, last
changed at `mtime`, or of a path that is `:absent`. The `permissions` are
`0o644` for a file and `0o755` for a directory unless given.

# Examples

```julia
Base.stat(store::Store, path::PosixPath) =
    if haskey(store, path) FileStatus(:file; size = length(store[path])) else FileStatus(:absent) end
```
"""
struct FileStatus <: AbstractStatus
    mode::UInt16
    size::Int64
    mtime::Float64
end

function FileStatus(kind::Symbol; size::Integer = 0, mtime::Real = 0.0, permissions::Union{Integer, Nothing} = nothing)
    haskey(STATUS_KINDS, kind) ||
        throw(ArgumentError("Cannot make the status of a `:$kind`. A `FileStatus` is of a `:file`, a `:directory`, a `:link`, or a path that is `:absent`."))
    type, usual = STATUS_KINDS[kind]
    FileStatus(type | something(permissions, usual), size, mtime)
end

Base.filemode(st::FileStatus) = UInt(st.mode)
Base.filesize(st::FileStatus) = st.size
Base.mtime(st::FileStatus) = st.mtime

"""
    PosixStat <: AbstractStatus
    PosixStat(st::AbstractStatus)

The record that a POSIX filesystem keeps of a file, with the fields of Base's
`StatStruct`: `device`, `inode`, `mode`, `nlink`, `uid`, `gid`, `rdev`, `size`,
`blksize`, `blocks`, `mtime` and `ctime`. All are zero for a path that leads
nowhere.

`PosixStat(st)` gives the record for any status, with zero for what `st` does
not tell.
"""
struct PosixStat <: AbstractStatus
    device::UInt
    inode::UInt
    mode::UInt
    nlink::Int
    uid::UInt
    gid::UInt
    rdev::UInt
    size::Int64
    blksize::Int64
    blocks::Int64
    mtime::Float64
    ctime::Float64
end

PosixStat(st::PosixStat) = st

function PosixStat(st::AbstractStatus)
    device, inode = @something fileid(st) (UInt(0), UInt(0))
    PosixStat(device, inode, UInt(filemode(st)), Int(ispath(st)), 0, 0, 0, filesize(st), 0, 0, mtime(st), ctime(st))
end

Base.filemode(st::PosixStat) = st.mode
Base.filesize(st::PosixStat) = st.size
Base.mtime(st::PosixStat) = st.mtime
Base.ctime(st::PosixStat) = st.ctime
fileid(st::PosixStat) = if !iszero(st.inode) st.device, st.inode end

"""
    absent() -> PosixStat

What `stat` and `lstat` give of a path that leads nowhere: a status that is not
`ispath`.
"""
absent() = PosixStat(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.0, 0.0)

# Errors

"""
    FilesystemError{Kind} <: Exception

The ways an operation on a path fails that callers act on:
[`MissingPath`](@ref), [`ExistingPath`](@ref), [`UnsupportedOperation`](@ref)
and [`PermissionDenied`](@ref). Any other failure is a `SystemError`.

Each has the `operation` that failed, the `path` it was asked of, as text, and
the `errnum` that the system gave or would have given.
"""
struct FilesystemError{Kind} <: Exception
    operation::String
    path::String
    errnum::Int32
    FilesystemError{Kind}(operation::AbstractString, path, errnum::Integer = first(errnos(FilesystemError{Kind}))) where {Kind} =
        new{Kind}(operation, string(path), errnum)
end

for (name, errnos, what) in ((:MissingPath, (:ENOENT, :ENOTDIR), "The path leads nowhere: nothing has that name, or a component of it is not a directory."),
                             (:ExistingPath, (:EEXIST,), "Something is already at the path, where the operation would make something new."),
                             (:UnsupportedOperation, (:EOPNOTSUPP, :EROFS), "The filesystem does not do the operation, or is read-only."),
                             (:PermissionDenied, (:EACCES, :EPERM), "The operation is not permitted of the path."))
    @eval begin
        @doc $("""
            $name(operation, path, [errnum = $(first(errnos))]) <: FilesystemError

        $what The `errnum` is $(join(map(errno -> "`$errno`", errnos), " or ")).
        """)
        const $name = FilesystemError{$(QuoteNode(name))}
        errnos(::Type{$name}) = $(Expr(:tuple, map(errno -> :(Libc.$errno), errnos)...))
    end
end

function Base.showerror(io::IO, err::FilesystemError{Kind}) where {Kind}
    print(io, Kind, ": ", err.operation)
    isempty(err.path) || print(io, ' ', repr(err.path))
    print(io, ": ", Libc.strerror(err.errnum))
end

# The `errno` of either kind of failure
errorcode(err::FilesystemError) = err.errnum
errorcode(err::SystemError) = err.errnum::Int32 # which Base leaves untyped

"""
    failure(operation, path, [errnum = Libc.errno()]) -> Exception

The exception for `operation` on `path` having failed with `errnum`: the
[`FilesystemError`](@ref) that the number is of, or else a `SystemError`.
"""
function failure(operation::AbstractString, path, errnum::Integer = Libc.errno())
    errnum in errnos(MissingPath) && return MissingPath(operation, path, errnum)
    errnum in errnos(ExistingPath) && return ExistingPath(operation, path, errnum)
    errnum in errnos(UnsupportedOperation) && return UnsupportedOperation(operation, path, errnum)
    errnum in errnos(PermissionDenied) && return PermissionDenied(operation, path, errnum)
    at = string(path)
    SystemError(if isempty(at) String(operation) else string(operation, ' ', repr(at)) end, errnum)
end

failed(operation::AbstractString, path, errnum::Integer = Libc.errno()) = throw(failure(operation, path, errnum))

# The status `st` of what is at `path`, if something is, or the error that its absence is
present(st::AbstractStatus, path = "") = if ispath(st) st else failed("stat", path, Libc.ENOENT) end

# What `f` gives, or the `stat` of nothing, for a filesystem that learns as an error that a path leads nowhere
function orabsent(f)
    try
        f()
    catch err
        err isa Union{SystemError, FilesystemError} || rethrow()
        errorcode(err) in (Libc.ENOENT, Libc.ENOTDIR) || rethrow()
        absent()
    end
end

"""
    filesystem(x::Union{AbstractFilesystem, Path}) -> AbstractFilesystem

The filesystem that `x` is, or lies within.
"""
filesystem(fs::AbstractFilesystem) = fs

"""
    isreadonly(fs::AbstractFilesystem) -> Bool

Whether `fs` refuses every modification, as opposed to merely not supporting
some. Defaults to `false`.
"""
Base.isreadonly(::AbstractFilesystem) = false

# The `errno` of a handle to what is no longer there, which Windows has no name for
const ESTALE = @static if isdefined(Libc, :ESTALE) Libc.ESTALE else Int32(116) end

unsupported(f::Fn, base::FilesystemBase, path) where {Fn <: Function} = unsupported(String(nameof(f)), base, path)
unsupported(operation::String, base::FilesystemBase, path) =
    throw(UnsupportedOperation(operation, path, if isreadonly(filesystem(base)) Libc.EROFS else Libc.EOPNOTSUPP end))

# Reading

Base.isopen(::AbstractFileHandle) = true
Base.close(::AbstractFileHandle) = nothing

Base.close(::AbstractFilesystem) = nothing

"""
    utime(path::Path, atime::Real, mtime::Real)

Set the times at which `path` was last read and last modified, in seconds
since the epoch.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function utime end

# Each operation, for a filesystem with no method of its own for it

handle(base::FilesystemBase, path::AbstractPath; kwargs...) = forward(handle, base, path; kwargs...)
children(base::FilesystemBase, path::AbstractPath) = forward(children, base, path)
linktext(base::FilesystemBase, path::AbstractPath) = forward(linktext, base, path)
Base.stat(base::FilesystemBase, path::AbstractPath) = forward(stat, base, path)
Base.lstat(base::FilesystemBase, path::AbstractPath) = forward(lstat, base, path)
Base.open(base::FilesystemBase, path::AbstractPath; kwargs...) = forward(open, base, path; kwargs...)
Base.isreadable(base::FilesystemBase, path::AbstractPath) = forward(isreadable, base, path)
Base.iswritable(base::FilesystemBase, path::AbstractPath) = forward(iswritable, base, path)
Base.isexecutable(base::FilesystemBase, path::AbstractPath) = forward(isexecutable, base, path)
Base.mkdir(base::FilesystemBase, path::AbstractPath; kwargs...) = forward(mkdir, base, path; kwargs...)
Base.touch(base::FilesystemBase, path::AbstractPath) = forward(touch, base, path)
Base.rm(base::FilesystemBase, path::AbstractPath; kwargs...) = forward(rm, base, path; kwargs...)
Base.symlink(base::FilesystemBase, path::AbstractPath, text::String) = forward(symlink, base, path, text)
Base.chmod(base::FilesystemBase, path::AbstractPath, mode::Integer) = forward(chmod, base, path, mode)
Base.chown(base::FilesystemBase, path::AbstractPath, owner::Integer, group::Integer) = forward(chown, base, path, owner, group)
utime(base::FilesystemBase, path::AbstractPath, atime::Real, mtime::Real) = forward(utime, base, path, atime, mtime)

linktext(hdl::AbstractFileHandle) = forward(linktext, hdl)
Base.stat(hdl::AbstractFileHandle) = forward(stat, hdl)
Base.lstat(hdl::AbstractFileHandle) = forward(lstat, hdl)
Base.open(hdl::AbstractFileHandle; kwargs...) = forward(open, hdl; kwargs...)
Base.isreadable(hdl::AbstractFileHandle) = forward(isreadable, hdl)
Base.iswritable(hdl::AbstractFileHandle) = forward(iswritable, hdl)
Base.isexecutable(hdl::AbstractFileHandle) = forward(isexecutable, hdl)
Base.chmod(hdl::AbstractFileHandle, mode::Integer) = forward(chmod, hdl, mode)
Base.chown(hdl::AbstractFileHandle, owner::Integer, group::Integer) = forward(chown, hdl, owner, group)
utime(hdl::AbstractFileHandle, atime::Real, mtime::Real) = forward(utime, hdl, atime, mtime)

Base.rename(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath; kwargs...) =
    transfer(Base.rename, base, path, tobase, topath; kwargs...)
Base.hardlink(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath) =
    transfer(hardlink, base, path, tobase, topath)

"""
    forward(f, base, path, arguments...; kwargs...)
    forward(f, handle, settings...; kwargs...)

Do the operation `f` of the interface on a `path` from `base`, or on what a
`handle` is of, where there is no method of `f` for that kind of base.

It is the one method to define for a kind of base that does the same with every
operation, whatever that is: a [`PassthroughFilesystem`](@ref) asks the
filesystem within, and a [`PathBacked`](@ref) handle its filesystem by path.
For any other, `f` is done by way of `stat` if it can be, and is otherwise an
[`UnsupportedOperation`](@ref).
"""
forward(f::Fn, base::FilesystemBase, path::AbstractPath, arguments...; kwargs...) where {Fn} = fallback(f, base, path)
forward(f::Fn, hdl::AbstractFileHandle, settings::Real...; kwargs...) where {Fn} = fallback(f, hdl)

fallback(f::Fn, base::FilesystemBase, path...) where {Fn} = unsupported(f, base, something(path..., ""))
fallback(::typeof(linktext), base::FilesystemBase, path...) = unsupported("readlink", base, something(path..., ""))
fallback(::typeof(lstat), base::FilesystemBase, path...) = stat(base, path...)
fallback(::typeof(isreadable), base::FilesystemBase, path...) = !iszero(uperm(stat(base, path...)) & 0x04)
fallback(::typeof(iswritable), base::FilesystemBase, path...) = !iszero(uperm(stat(base, path...)) & 0x02)
fallback(::typeof(isexecutable), base::FilesystemBase, path...) = !iszero(uperm(stat(base, path...)) & 0x01)

# As `forward`, for an operation from one path to another. Between two filesystems it is `EXDEV`, whatever they support
function transfer(f::Fn, base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath; kwargs...) where {Fn}
    filesystem(base) === filesystem(tobase) || failed(String(nameof(f)), path, Libc.EXDEV)
    fallback(f, base, path)
end

# The names of the `entries` of a directory, read at once so that the listing holds nothing open on it after
function entrynames(entries)
    try
        [String(basename(entry)) for entry in entries]
    finally
        donewith(entries)
    end
end

entrynames(::Nothing) = String[]
donewith(entries) = nothing

"""
    removetree(base, path)

Remove what is at `path` from `base`, with all that is within it if it is a
directory. A symbolic link is itself removed, and not followed.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function removetree(base::FilesystemBase, path::P) where {P <: AbstractPath}
    if isdir(lstat(base, path))
        dir = handle(base, path; follow = false)
        try
            foreach(name -> removetree(dir, P(name)), entrynames(children(dir)))
        finally
            close(dir)
        end
    end
    rm(base, path)
end

function Base.mkpath(base::FilesystemBase, path::AbstractPath; mode::Integer = 0o777)
    st = stat(base, path)
    isdir(st) && return
    ispath(st) && failed("mkpath", path, Libc.EEXIST)
    above = parent(path)
    isnothing(above) || mkpath(base, above; mode)
    try
        mkdir(base, path; mode)
    catch err # made by another in the meantime
        err isa ExistingPath && isdir(stat(base, path)) || rethrow()
    end
    nothing
end

# The flags that the keyword arguments of `open` amount to, and whether they are to modify the file
openoptions(; lock::Bool = true, mode::Integer = 0, exclusive::Bool = false, kwargs...) = Base.open_flags(; kwargs...)
modifies(opts::NamedTuple) = opts.write || opts.create || opts.truncate || opts.append

Base.truncate(base::FilesystemBase, path::AbstractPath, size::Integer) =
    open(io -> (truncate(io, size); nothing), base, path; write = true, create = false, truncate = false)
Base.truncate(hdl::AbstractFileHandle, size::Integer) =
    open(io -> (truncate(io, size); nothing), hdl; write = true, create = false, truncate = false)

# Copying

"""
    copyfile(base, path, tobase, topath)

Copy the content of the file at `path` from `base` to a new file at `topath`
from `tobase`. A symbolic link at `path` is followed. Throws `ExistingPath` if
there is anything at `topath`, a symbolic link included, which has to be found in
making the file and not by looking first.

The two ends may lie in different filesystems. A filesystem implements this for
both ends within itself when it has a cheaper way to copy than through `open`,
which is the default.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function copyfile(base::FilesystemBase, path::AbstractPath, tobase::FilesystemBase, topath::AbstractPath)
    mode = filemode(stat(base, path)) & 0o777
    open(base, path) do from
        open(to -> write(to, from), tobase, topath; write = true, create = true, exclusive = true, mode)
    end
    nothing
end

Base.pathof(hdl::AbstractFileHandle) = unsupported("pathof", hdl, "")
Base.hardlink(hdl::AbstractFileHandle, ::FilesystemBase, ::AbstractPath) = unsupported("hardlink", hdl, "")

"""
    children(path::Path) -> Union{Nothing, iterator of Entry}

The entries of the directory that `path` resolves to, or `nothing` if it does
not resolve to a directory.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
children

# Path standard type

"""
    Path{H} (alias for AbstractResolvable{H <: AbstractFileHandle})

Abstract type for all that can be resolved to a file handle of type `H`: a
path within a filesystem, a path from a handle, a directory entry, and a handle
itself. `Path` alone is any of these, of any filesystem.
"""
const Path{H <: AbstractFileHandle} = AbstractResolvable{H}

Base.arg_gen(path::Path) =
    throw(ArgumentError("Cannot pass $path to a command, which cannot see into a $(nameof(typeof(filesystem(path)))). Copy it to a local path, or pipe its contents."))

Base.read(path::Path) = open(contents, path)
Base.read(path::Path, ::Type{String}) = String(read(path))
Base.read(path::Path, ::Type{T}) where {T} = open(io -> read(io, T), path)
Base.read!(path::Path, array::AbstractArray) = open(io -> read!(io, array), path)

# The whole of what `io`, which has just been opened, reads
contents(io::IO) = read(io)

for f in (:readline, :readlines, :countlines)
    @eval Base.$f(path::Path; kwargs...) = open(io -> $f(io; kwargs...), path)
end

function Base.eachline(path::Path; keep::Bool = false)
    io = open(path)
    Base.EachLine(io; ondone = () -> close(io), keep)
end

# With BufferIO.jl

"""
    reader(f, file::Path)
    writer(f, file::Path)

Call `f` with a `BufReader` or `BufWriter` of [BufferIO.jl](https://github.com/BioJulia/BufferIO.jl)
for `file`, and close it after. This needs BufferIO to be loaded.

A `writer` for a path has the file be what is written, as `write` does. For a
handle it writes over what is there, and keeps the rest.

A handle on the local filesystem that was taken to `read` or `write` is read
and written by position, and so each reader and writer has its own: any number
can use the one handle at once. That is not so on Windows, or of other
filesystems, where they are as the streams that `open` gives.

# Examples

```julia
using Paths, BufferIO

Paths.reader(p"data.txt") do io
    count(isempty, line_views(io))
end
```
"""
function reader end

@doc (@doc reader) function writer end

unloaded(name) = throw(ArgumentError("`Paths.$name` gives a `Buf$(uppercasefirst(name))` of BufferIO.jl, which is not loaded. Load it with `using BufferIO`."))
reader(::Any...) = unloaded("reader")
writer(::Any...) = unloaded("writer")

# Path: mapreduce

struct MapReducer{BF, LF, MF, RF, IF}
    branchfn::BF
    leaffn::LF
    mergefn::MF
    reducefn::RF
    ignore::IF
    followlinks::Bool
    within::Vector{NTuple{2, UInt}} # the directories being walked, by device and inode: kept only to follow links
end

# `(b, vs) -> reduce(op, vs; init = b)` boxes its kwargs and generator and defeats inference in the recursion
struct SeededFold{O} <: Function
    op::O
end

function (fold::SeededFold)(seed, values)
    for value in values
        seed = fold.op(seed, value)
    end
    seed
end

(m::MapReducer)(node) = m(node, children(node))

function (m::MapReducer)(node, entries)
    isnothing(entries) && return m.leaffn(node)
    value(entry) = if (m.followlinks || !islink(entry)) && isdir(entry) entered(m, entry) else m.leaffn(entry) end
    m.mergefn(m.branchfn(node), m.reducefn(Iterators.map(value, Iterators.filter(!m.ignore, entries))))
end

# What tells the directory `dir` from the others being walked, where its filesystem can
walked(dir) = @something fileid(stat(dir)) (UInt(0), UInt(0))

# A link is followed only to a directory that it is not within, or the walk would never end
function entered(m::MapReducer, dir)
    m.followlinks || return m(dir)
    id = walked(dir)
    islink(dir) && id in m.within && return m.leaffn(dir)
    push!(m.within, id)
    value = m(dir)
    pop!(m.within)
    value
end

"""
    mapreducepath(branchfn::Function, leaffn::Function, mergefn::Function, reducefn::Function, path::Path; [ignore::Function, followlinks::Bool])
    mapreducepath([branchfn::Function = leaffn], leaffn::Function, reduceop::Function, path::Path; [ignore::Function, followlinks::Bool])

Traverse a filesystem, accumulating mapped values.

The `branchfn -> B` transformation is applied to each node whose children are
enumerated (a branch, even if it turns out to have no children), and the
`leaffn -> L` transformation is applied to every other node (a leaf). The
results are then reduced with either `reduceop`, folding the children's values
onto the branch value (`reduce(reduceop, L..., init = B)`), or
`mergefn(B, reducefn(L...))`, where `reducefn` must handle an empty iterator.

An entry for which `ignore` is true is left out altogether: it is passed to
neither function, and is not entered if it is a directory. Symbolic links to
directories are leaves unless `followlinks` is set, and even then a link to a
directory that it is within is a leaf, so that the traversal ends.

The traversal is a complete fold of the tree: it cannot stop early, visits
entries in no particular order (so `reducefn`/`reduceop` should be associative
and commutative), and does not expose depth. Entries are only guaranteed valid
within the calls made for the directory that contains them; resolve anything
you want to keep (such as a path or `stat`) inside `leaffn`. If `reduceop` is
used, it should be a binary function that combines two values
(`reduceop(::L, ::L)`). If `reducefn` is used, it is supplied a single-pass
iterator of leaf values.

When using `reduceop`, it is possible to omit `branchfn` for convenience, in
which case `leaffn` is used for both branches and leaves.

# Examples

Count the total number of locations one may reach from a path:

```julia
numdest(path) = mapreducepath(_ -> 1, +, path)
```

Count only the number of directories entered under a path:

```julia
numdirs(path) = mapreducepath(_ -> 1, _ -> 0, +, path)
```

List the names of all leaves under a path, accumulating into one vector per
directory:

```julia
leafnames(path) = mapreducepath(_ -> String[], p -> [String(basename(p))], (_, names) -> names,
                                names -> reduce(append!, names; init = String[]), path)
```

Find the most steps one could take starting from a path:

```
maxdepth(path) = mapreducepath(_ -> nothing, _ -> 1, (_, dmax) -> dmax + 1, depths -> maximum(depths, init=0), path)
```
"""
function mapreducepath(branchfn::FB, leaffn::FL, mergefn::FM, reducefn::FR, path::Path;
                       ignore::FI = Returns(false), followlinks::Bool = false) where {
                           FB <: Function, FL <: Function, FM <: Function, FR <: Function, FI <: Function}
    within = NTuple{2, UInt}[]
    followlinks && push!(within, walked(path))
    MapReducer(branchfn, leaffn, mergefn, reducefn, ignore, followlinks, within)(path)
end

mapreducepath(branchfn::FB, leaffn::FL, op::FO, path::Path; ignore::FI = Returns(false),
              followlinks::Bool = false) where {FB <: Function, FL <: Function, FO <: Function, FI <: Function} =
    mapreducepath(branchfn, leaffn, SeededFold(op), identity, path; ignore, followlinks)

mapreducepath(nodefn::FN, op::FO, path::Path; ignore::FI = Returns(false), followlinks::Bool = false) where {FN <: Function, FO <: Function, FI <: Function} =
    mapreducepath(nodefn, nodefn, op, path; ignore, followlinks)
