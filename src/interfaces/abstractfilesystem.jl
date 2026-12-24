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

### Metadata

```julia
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

"""
    fileid(st) -> Union{Nothing, Tuple{UInt, UInt}}

What tells the file that `st` is of from every other: its device and inode,
or `nothing` where the filesystem does not number its files.
"""
fileid(::AbstractStatus) = nothing

# What there is to a filesystem beside its operations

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

# Operations that are not from `Base`

"""
    utime(path::Path, atime::Real, mtime::Real)

Set the times at which `path` was last read and last modified, in seconds
since the epoch.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function utime end

"""
    removetree(base, path)

Remove what is at `path` from `base`, with all that is within it if it is a
directory. A symbolic link is itself removed, and not followed.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function removetree end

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
function copyfile end

"""
    children(path::Path) -> Union{Nothing, iterator of Entry}

The entries of the directory that `path` resolves to, or `nothing` if it does
not resolve to a directory.

!!! note
     Part of the [`AbstractFilesystem`](@ref) interface.
"""
function children end

# Path standard type

"""
    Path{H} (alias for AbstractResolvable{H <: AbstractFileHandle})

Abstract type for all that can be resolved to a file handle of type `H`: a
path within a filesystem, a path from a handle, a directory entry, and a handle
itself. `Path` alone is any of these, of any filesystem.
"""
const Path{H <: AbstractFileHandle} = AbstractResolvable{H}
