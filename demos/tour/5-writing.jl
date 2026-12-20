# # Writing a filesystem
#: brief
# A filesystem can be implemented with three methods. The other operations are
# derived from them.

#
# The filesystems in the previous chapter use the same public interface that any
# package can implement. A package can add a filesystem of its own, such as an
# object store or a git repository, and its own path type, such as a URL.
# This chapter makes a filesystem from a key-value store and shows which
# operations are then provided automatically. At the full level of detail it
# also shows the code, makes the store writable, and adds a filesystem with its
# own handle type and a path type for URLs. The interface is small, so a new
# filesystem takes little code, and existing code written for `Path` works with
# it.

# ## Three methods
#: about ergonomics
#: brief
# A key-value store becomes a filesystem by implementing `stat`, `open` and
# `children`.

#
# The example is a key-value store: a table that maps keys such as `src/a.jl` to
# contents. Object stores such as S3 work this way. There are no directories,
# only keys with common prefixes, and the only way to refer to an object is by
# its key.
#
# Each filesystem declares the type of its handles. A filesystem that can only
# refer to an object by its path uses `PathHandle`, which supplies `handle`. It
# then needs three methods: `stat`, `open` and `children`, each taking the
# filesystem and a path. `children` returns the directory's handle paired with
# the names in it, or `nothing` if the path is not a directory.

#: all
#: show
struct KeyValueFilesystem <: AbstractFilesystem{PathHandle{KeyValueFilesystem, PosixPath}}
    objects::Dict{String, String}
end

#: short
# ```julia
# Base.stat(fs::KeyValueFilesystem, path::PosixPath)::FileStatus
# Base.open(fs::KeyValueFilesystem, path::PosixPath; kwargs...)::IO
# Paths.children(fs::KeyValueFilesystem, path::PosixPath)::Union{Pair, Nothing}
# ```

#: full
#: show
key(path::PosixPath) = chopprefix(String(path), "/")
isprefix(fs::KeyValueFilesystem, key) = isempty(key) || any(startswith(key * "/"), keys(fs.objects))

function Base.stat(fs::KeyValueFilesystem, path::PosixPath)
    if haskey(fs.objects, key(path))
        FileStatus(:file; size = ncodeunits(fs.objects[key(path)]))
    elseif isprefix(fs, key(path))
        FileStatus(:directory)
    else
        FileStatus(:absent)
    end
end

function Base.open(fs::KeyValueFilesystem, path::PosixPath; write::Bool = false, kwargs...)
    write && throw(UnsupportedOperation("open", path, Libc.EROFS))
    haskey(fs.objects, key(path)) || throw(MissingPath("open", path))
    IOBuffer(fs.objects[key(path)])
end

function Paths.children(fs::KeyValueFilesystem, path::PosixPath)
    isprefix(fs, key(path)) && !haskey(fs.objects, key(path)) || return
    prefix = if isempty(key(path)) "" else key(path) * "/" end
    beneath = (chopprefix(object, prefix) for object in keys(fs.objects) if startswith(object, prefix))
    names = unique(first(eachsplit(rest, '/')) for rest in beneath if !isempty(rest))
    handle(fs, path) => sort!(names)
end

# Those three methods are the complete implementation. The interface allows for
# a store without directories: it does not require that an empty
# directory can exist, or that `mkdir` has any effect.
#
# !!! practice "In practice"
#     {bug} `S3Path` implements an interface designed around local disks. How
#     its directories should behave (as empty placeholder objects, or as
#     prefixes only) has been an open question since 2021
#     ([AWSS3.jl#224](https://github.com/JuliaCloud/AWSS3.jl/issues/224)).

#: standard
# ## Derived operations
#: about ergonomics
#: brief
# The three methods provide reading, listing, walking, handles, copying to other
# filesystems, and use under the layers of the previous chapter.

#
# The other read operations are derived from those three methods. Paths in the
# store can be read, listed and queried like any other paths.

#: all
#: show
objects = Dict("readme.md" => "hello", "src/a.jl" => "1 + 1", "src/deep/b.jl" => "2");
store = KeyValueFilesystem(objects);
bucket = root(store);
read(p"$bucket/readme.md", String)
readdir(bucket), readdir(p"$bucket/src")
isdir(p"$bucket/src"), isfile(p"$bucket/src/a.jl"), filesize(p"$bucket/src/a.jl")
ispath(p"$bucket/nowhere")

# Operations built on those also work: handles, paths relative to a handle, and
# tree walks.

#: show
src = handle(p"$bucket/src");
read(p"$src/deep/b.jl", String)
mapreducepath(_ -> 0, filesize, +, bucket)

# Any function written for `Path` works too, including `cp` to a different
# filesystem. It does not need to know about the store.

#: show
wordcount(file::Path) = length(split(read(file, String)))
wordcount(p"$bucket/src/a.jl")
memory = MemoryFilesystem();
local_copy = p"$memory/copy"
cp(bucket, local_copy);
readdir(p"$local_copy/src")

#: full
# The store also works with the layers. It is read-only, because it does not
# implement writing. Under a copy-on-write layer it becomes writable, with no
# additional code.

#: full
#: show throws
write(p"$bucket/notes.md", "new")
#: full
#: show
changes = MemoryFilesystem();
editable = root(CopyOnWriteFilesystem(store, changes));
write(p"$editable/notes.md", "new");
readdir(editable)

#: standard
# ## Parts of the interface
#: about ergonomics
#
# The interface is divided into parts, so that a filesystem only implements the
# operations that its storage supports. Only the first part is required.
#
# | Part | The filesystem implements | Derived operations |
# |:------|:------------------------|:-------------|
# | Reading | `handle`, `stat`, `open`, `children` | `read`, `readdir`, `isfile` and the other predicates, `filesize`, `mtime`, walking |
# | Creating | `open` to write, `mkdir`, `rm` | `write`, `cp`, `mkpath`, removal of whole trees |
# | Modifying | `open` to append, `rename`, `touch` | `mv`, `truncate` |
# | Metadata | `chmod`, `chown`, `utime` | |
# | Links | `lstat`, `symlink`, `linktext`, `hardlink` | `islink`, `readlink`, `realpath` |
#
# Calling an operation that a filesystem does not implement throws an
# `UnsupportedOperation`. It carries the error number that the operating system
# would give: `EROFS` for a read-only filesystem, and `EOPNOTSUPP` otherwise.
#
# {full} If the storage has a more efficient way to perform a derived operation,
# such as a server-side copy or removing a tree in one request, the filesystem
# can implement that operation directly, and it replaces the derived version.
#
# {full} On Linux, any filesystem that implements this interface can also be
# mounted with FUSE and used by other programs.
#
# !!! design "Design"
#     An unsupported operation fails in the same way as a write to a disk that
#     is mounted read-only. Code already has to handle that, and the same
#     handling works for a read-only archive. There is nothing to check first.
#
#     {full} The alternative is a set of traits that report what a filesystem
#     supports. A trait checked in advance can be out of date when the
#     operation runs, which is the check-then-use problem that handles avoid.
#     It also adds a second code path that each caller has to get right.

#: full
# !!! practice "In practice"
#     A proposal from 2024 would divide FilePathsBase.jl's single interface
#     into reading, writing and listing, so that a store implements only what
#     it supports
#     ([FilePathsBase.jl#177](https://github.com/rofinn/FilePathsBase.jl/issues/177)).
#     Zarr.jl defines its own storage interface, with backends for directories,
#     dictionaries, zip files, S3 and HTTP
#     ([`Storage.jl`](https://github.com/JuliaIO/Zarr.jl/blob/master/ZarrCore/src/Storage/Storage.jl)).

#: full
# ## Writing to the store
#: about ergonomics
#
# The store so far is read-only. The second part of the interface is creating:
# `open` to write, `mkdir` and `rm`. An object store receives each object in one
# request, so written data is buffered in memory and stored when the file is
# closed.

#: show
struct Upload <: IO
    store::KeyValueFilesystem
    key::String
    data::IOBuffer
end
Base.unsafe_write(upload::Upload, from::Ptr{UInt8}, n::UInt) =
    unsafe_write(upload.data, from, n)
function Base.close(upload::Upload)
    upload.store.objects[upload.key] = String(take!(upload.data))
    nothing
end
function Base.open(fs::KeyValueFilesystem, path::PosixPath;
                   write::Bool = false, kwargs...)
    write || return IOBuffer(fs.objects[key(path)])
    Upload(fs, key(path), IOBuffer())
end

# A store has no directories, but code that copies a tree creates them first. The
# store can record a directory as an empty object whose key ends in `/`, as the
# web consoles of object stores do. `rm` removes either kind of key.

#: show
function Base.mkdir(fs::KeyValueFilesystem, path::PosixPath; kwargs...)
    fs.objects[key(path) * "/"] = ""
    nothing
end
function Base.rm(fs::KeyValueFilesystem, path::PosixPath; kwargs...)
    ispath(stat(fs, path)) || throw(MissingPath("rm", path))
    delete!(fs.objects, key(path))
    delete!(fs.objects, key(path) * "/")
    nothing
end

# With those, `write`, `cp`, `mv` and the removal of a tree all work, including
# to and from other filesystems. `mv` is a copy and a removal here, because the
# store does not implement `rename`.

#: show
write(p"$bucket/notes.md", "new");
cp(local_copy, p"$bucket/backup");
readdir(p"$bucket/backup")
mv(p"$bucket/notes.md", p"$bucket/backup/notes.md");
sort!(collect(keys(objects)))
rm(p"$bucket/backup"; recursive = true);
sort!(collect(keys(objects)))

#: full
# ## A custom handle type
#: about correctness
#
# A `PathHandle` refers to a file by its path alone. A filesystem that has a better
# way to refer to a file declares its own handle type. The snapshot filesystem
# in the prototype stores a directory tree the way git does: each file and each
# directory listing is stored once, under the hash of its contents, and a handle
# is that hash. The filesystem and handle types are declared together, because
# each refers to the other:
#
# ```julia
# typegroup
#     struct SnapshotFilesystem <: AbstractFilesystem{ObjectHandle}
#         store::ObjectStore
#         root::UInt64
#     end
#     struct ObjectHandle <: AbstractFileHandle{SnapshotFilesystem, ObjectHandle}
#         fs::SnapshotFilesystem
#         id::UInt64
#         mode::UInt16
#     end
# end
# ```
#
# The snapshot filesystem implements `handle` for a path, and `stat`, `open` and
# `children` for a handle. Making one records the contents of a directory as
# they are at that moment.

#: show
draft = root(MemoryFilesystem());
mkdir(p"$draft/src");
write(p"$draft/src/a.jl", "f(x) = x");
write(p"$draft/src/b.jl", "f(x) = x");
write(p"$draft/readme", "first");
kept = Paths.ObjectStore();
before = root(Paths.SnapshotFilesystem(kept, draft));

# Two files with the same contents have the same handle, so `samefile` compares
# contents without reading them.

#: show
samefile(handle(p"$before/src/a.jl"), handle(p"$before/src/b.jl"))

# A snapshot does not change when the directory changes, and a later snapshot
# shares all unchanged content. The two snapshots have three files each, and the
# store holds three file contents in total.

#: show
write(p"$draft/readme", "second");
after = root(Paths.SnapshotFilesystem(kept, draft));
read(p"$before/readme", String), read(p"$after/readme", String)
length(kept.blobs)
wordcount(p"$before/src/a.jl")

#: full
# ## A custom path type
#: about correctness ergonomics
#
# `PosixPath` and `WindowsPath` are two pure path types, and a package can
# define another. A URL has the same shape as a path: a root, which is its
# scheme and host, and segments separated by `/`. A new path type defines its
# separator and how its text is parsed. Everything else comes from the generic
# path that it wraps.

#: show
struct URLPath <: Paths.PlainPath{Paths.Unbound}
    path::Paths.GenericPlainPath{URLPath}
end
Paths.genericpath(url::URLPath) = url.path
Paths.separator(::Type{URLPath}) = '/'
Paths.pseudoself(::Type{URLPath}) = "."
Paths.pseudoparent(::Type{URLPath}) = ".."
## URL segments follow the same rules as POSIX segments
Paths.validate_path(E::Type{<:Paths.InvalidSegment}, ::Type{URLPath},
                    segment::AbstractString, multipart::Bool = true) =
    Paths.validate_path(E, PosixPath, segment, multipart)
function URLPath(text::String)
    origin = match(r"^\w+://[^/]*", text)
    rootlen = if isnothing(origin) 0 else ncodeunits(origin.match) end
    URLPath(Paths.parsepath(URLPath, text, rootlen))
end
Base.parse(::Type{URLPath}, text::AbstractString) = URLPath(String(text))

# The pure path operations then work on URLs. A URL is normalised when it is
# created and compared by segment. Paths of different types cannot be joined.

#: show
page = URLPath("https://example.org/docs//api/./index.html")
root(page), parent(page), basename(page)
joinpath(parent(page), URLPath("../guide/intro.html"))
startswith(page, URLPath("https://example.org/doc"))

#: show throws
joinpath(page, PosixPath("local/file"))

# A filesystem can use this path type. The one below imitates a web server: its
# table holds the response for each URL. A web server does not list directories,
# so `children` returns `nothing`, and the filesystem is read-only.

#: show
struct Website <: AbstractFilesystem{PathHandle{Website, URLPath}}
    pages::Dict{String, String}
end
function Base.stat(site::Website, url::URLPath)
    page = get(site.pages, String(url), nothing)
    isnothing(page) && return FileStatus(:absent)
    FileStatus(:file; size = ncodeunits(page), permissions = 0o444)
end
Base.open(site::Website, url::URLPath; kwargs...) =
    IOBuffer(site.pages[String(url)])
Paths.children(::Website, ::URLPath) = nothing

# A path in this filesystem is a URL combined with the site, and it is read like
# any other path. A literal can start with such a path and extend it.

#: show
site = Website(Dict(
    "https://example.org/docs/index.html" => "<h1>Docs</h1>",
    "https://example.org/docs/guide.html" => "<p>Start here.</p>"));
docs = FilePath(site, URLPath("https://example.org/docs"));
read(p"$docs/index.html", String)
isfile(p"$docs/guide.html"), isfile(p"$docs/missing.html")
wordcount(p"$docs/guide.html")
cp(p"$docs/guide.html", p"$memory/guide.html");
read(p"$memory/guide.html", String)
