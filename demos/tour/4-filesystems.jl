# # Other filesystems
#: brief
# A path includes the filesystem it belongs to. Code written for `Path` works
# with any filesystem. The filesystems shown here are demonstrations, not part
# of the proposal.

#
# Almost all of the paths so far belong to the local filesystem, because that is
# what `p"..."` creates. The filesystem is part of the path, and it can be a
# different one. The local filesystem is not a special case: it implements the
# same interface as the others.

home = p"/home"
filesystem(home)

# A filesystem is a type that implements a small interface: resolving a path to
# a handle, `stat`, `open`, listing `children`, and optionally more. Code
# written for `Path` works with any of them. Most of the filesystems in this
# chapter are *layers*, which wrap another filesystem and change one aspect of
# its behaviour.
#
# Of the filesystems shown here, only the local one is part of the proposal,
# together with the interface. The others are demonstrations of what the
# interface allows. Those that are not public are written with the `Paths.`
# prefix.
#
# The function below is written once, for `Path`. Later sections call it on
# paths in other filesystems.

function census(dir::Path)
    files = mapreducepath(_ -> 0, _ -> 1, +, dir)
    bytes = mapreducepath(_ -> 0, filesize, +, dir)
    (; files, bytes)
end
basedir = normpath(Sys.BINDIR, "..", "share", "julia", "base");
census(LocalFilepath(basedir))

# ## An in-memory filesystem
#: about ergonomics performance
#: brief
# `MemoryFilesystem` stores files in memory. Code written for `Path` runs on it
# unchanged, which makes tests faster and independent of the disk.

#
# `MemoryFilesystem` stores its files in memory. `root` gives the path at the
# root of a filesystem, and a literal that begins with a filesystem,
# `p"$fs/..."`, is a path from there. Both work like any other path.

memory = MemoryFilesystem()
scratchpad = root(memory)
write(p"$memory/hello.txt", "hello");
mkdir(p"$scratchpad/sub");
readdir(scratchpad)
census(scratchpad)
memory

# The most common use is testing. Consider a function that rotates log files. If
# it takes strings, it can only be tested on disk: each test creates a temporary
# directory, fills it, and removes it afterwards. If it takes paths, the same
# function can be tested in memory.

#: base
function rotate(dir::String)
    log = joinpath(dir, "log")
    old = joinpath(dir, "log.1")
    older = joinpath(dir, "log.2")
    isfile(old) && mv(old, older; force = true)
    isfile(log) && mv(log, old)
    touch(log)
end
testondisk() = mktempdir() do dir
    write(joinpath(dir, "log"), "newest")
    write(joinpath(dir, "log.1"), "older")
    rotate(dir)
    old = read(joinpath(dir, "log.1"), String)
    older = read(joinpath(dir, "log.2"), String)
    old, older
end
testondisk()
#: paths
function rotate(dir::Path)
    log = p"$dir/log"
    old = p"$dir/log.1"
    older = p"$dir/log.2"
    isfile(old) && mv(old, older; force = true)
    isfile(log) && mv(log, old)
    touch(log)
end
function testinmemory()
    dir = root(MemoryFilesystem())
    write(p"$dir/log", "newest")
    write(p"$dir/log.1", "older")
    rotate(dir)
    old = read(p"$dir/log.1", String)
    older = read(p"$dir/log.2", String)
    old, older
end
testinmemory()

#: measure Test a function that rotates log files
#: base
testondisk()
#: paths
testinmemory()

# The in-memory test also cannot leave files behind, cannot conflict with
# another test, and cannot fail during cleanup because a file is still open.
#
# !!! design "Design"
#     The filesystem is part of each path, so `/etc` on this machine and `/etc`
#     in an archive are different values. A function does not need a separate
#     argument to say which filesystem its paths belong to.
#
#     {full} The alternatives are to pass the filesystem alongside a string
#     path, as Go's `io/fs` does, or to name it with a scheme prefix in the
#     string, as Python's `fsspec` does. With the first, every call takes two
#     arguments that must match, and the path is a string again. With the
#     second, only filesystems registered under a scheme can be used.
#
# !!! practice "In practice"
#     Code that takes a file name can only be given a file on disk. {bug} To
#     load a JLD2 file fetched from object storage, users first wrote it into
#     the working directory, "just to load using a filename"
#     ([JLD2.jl#346](https://github.com/JuliaIO/JLD2.jl/issues/346)). {bug} A
#     spreadsheet inside a zip archive had to be written to a temporary file,
#     because `XLSX.openxlsx` "expects a filepath (as string)"
#     ([Discourse 95664](https://discourse.julialang.org/t/95664)).

# ## A read-only view
#: about correctness ergonomics
#: brief
# `ReadOnlyFilesystem` wraps a filesystem and rejects writes. A path in it can
# be passed to code that should only read. Here `readonly` is the directory
# `sitepath`, in the read-only filesystem.

#
# To let code read a directory, a program passes it the directory's path. The
# code can then do anything there that the process has permission to do. There
# is no way to pass read-only access.
#
# `ReadOnlyFilesystem` wraps a filesystem and rejects every modification. A path
# in it is passed around like any other path, and the code that receives it does
# not need to know about the restriction.

#: hide
site = scratch("site")

#: all
#: show
sitepath = LocalFilepath(site);
mkdir(p"$sitepath/cache");
write(p"$sitepath/cache/index", "x");
tidy(dir::Path) = rm(p"$dir/cache"; recursive = true)
readonlyfs = ReadOnlyFilesystem(filesystem(sitepath));
readonly = FilePath(readonlyfs, convert(PosixPath, sitepath));
read(p"$readonly/cache/index", String)
#: all
#: show throws
tidy(readonly)

# `readonly` is the same directory as `sitepath`, in the read-only filesystem.
# `tidy` is written for any `Path`. Given this one, its `rm` fails.

# ## A jail
#: about correctness
#: brief
# `JailedFilesystem` makes a directory the root of a filesystem. Neither `..`
# nor a symbolic link can lead outside it. Here `dest/logs` is a symbolic link
# to a directory outside `dest`, and `written` lists the files that exist
# afterwards.

#
# Unpacking an archive, serving files over HTTP and saving an upload all read or
# write at a path built from an untrusted name, which is supposed to stay inside
# a particular directory. A name that contains `..` escapes the directory. So
# does a name that passes through an existing symbolic link, and checking the
# text of the name cannot detect that.
#
# `JailedFilesystem` makes a directory the root of its own filesystem. Inside
# it, `/` is that directory, the parent of the root is the root, and symbolic
# links are followed only if they stay inside.
#
# In the example, `arena()` makes a directory that holds `dest` and `elsewhere`,
# and `dest/logs` is a symbolic link to `elsewhere`. Three members are written
# into `dest`, and `written` lists the files that exist afterwards.

#: all
members = ["notes.txt" => "fine",
           "../escaped.txt" => "escaped through ..",
           "logs/app.log" => "escaped through a link"];

#: hide
function arena()
    dir = scratch("unpack")
    mkdir(joinpath(dir, "dest")); mkdir(joinpath(dir, "elsewhere"))
    symlink(joinpath(dir, "elsewhere"), joinpath(dir, "dest", "logs"))
    dir
end
written(dir) = sort!([relpath(joinpath(at, file), dir) for (at, _, files) in walkdir(dir) for file in files])

#: base
dir = arena();
for (name, content) in members
    write(joinpath(dir, "dest", name), content)
end
written(dir)
#: paths
dir = arena();
here = LocalFilepath(dir);
jail = JailedFilesystem(p"$here/dest");
dest = handle(root(jail));
for (name, content) in members
    member = joinpath(dest, PosixPath(name))
    try
        write(member, content)
    catch err
        println(name, ": ", sprint(showerror, err))
    end
end
written(dir)

# With Base, two of the three files are written outside `dest`. In the jail, the
# file whose name contains `..` is written inside it, as `dest/escaped.txt`. The
# write through the symbolic link fails, because the link's target is looked up
# inside the jail, where it does not exist. On Linux the confinement is
# done by the kernel in a single call (`openat2` with `RESOLVE_IN_ROOT`), so
# there is no gap between checking a path and using it.
#
# !!! design "Design"
#     A path relative to a directory handle can still leave the directory
#     through `..` or a symbolic link, as it can with the underlying system
#     calls. Most code that works relative to a directory relies on this.
#     Confinement is therefore opt-in: a program gets it by making the
#     directory a `JailedFilesystem`.
#
#     {full} Confining every path that starts from a handle, as WASI does, would
#     make each handle a grant of access to its directory alone. It would also
#     make `p"$dir/../sibling"` an error in ordinary code.
#
# !!! practice "In practice"
#     {bug} Tar.jl guards against escapes through links by tracking, as
#     strings, every symbolic link that the archive has created so far. Its author described it as
#     "impressively tricky to detect all the ways that symlinks can create
#     circularity or escape from the archive"
#     ([BinaryBuilder.jl#958](https://github.com/JuliaPackaging/BinaryBuilder.jl/issues/958)).
#     {bug} In 2026 a second check, against the files on disk, was added
#     ([Tar.jl#207](https://github.com/JuliaIO/Tar.jl/pull/207)).


#: standard
# ## Copy-on-write
#: about performance
#: brief
# `CopyOnWriteFilesystem` stores changes in a second filesystem and leaves the
# original unchanged. A file is copied only when it is modified.

#
# To try a change on a directory tree without modifying it (a build, a
# migration, a test that writes files), the usual approach is to copy the whole
# tree first, even if the change touches a single file.
#
# `CopyOnWriteFilesystem` takes a base filesystem and a second filesystem for
# changes. Reads come from the base unless the file has been changed, and writes
# go to the second filesystem. In this example the base is a directory of 400
# files, made into a filesystem with `JailedFilesystem`, and the changes are
# stored in memory.

#: hide
tree = scratch("tree")

#: all
#: show
foreach(1:400) do n
    write(joinpath(tree, "file$n"), rand(UInt8, 16_384))
end
treepath = LocalFilepath(tree);

#: all
#: measure Change one file in a copy of a tree
#: base
mktempdir() do tmp
    copy = joinpath(tmp, "tree")
    cp(tree, copy)
    write(joinpath(copy, "file1"), "changed")
    changed = read(joinpath(copy, "file1"), String)
    changed, filesize(joinpath(copy, "file2"))
end
#: paths
begin
    base = JailedFilesystem(treepath)
    changes = MemoryFilesystem()
    cow = CopyOnWriteFilesystem(base, changes)
    copy = root(cow)
    write(p"$copy/file1", "changed")
    changed = read(p"$copy/file1", String)
    seen = changed, filesize(p"$copy/file2")
    close(base)
    seen
end

#: full
# The original file is unchanged:

#: full
filesize(p"$treepath/file1")

#: full
# ## Merged directories
#: about ergonomics
#: brief
# `MergedFilesystem` combines several filesystems into one. Each name is taken
# from the first one that contains it.

#
# Some lookups search several directories in order: user settings before system
# settings, or a project's files before a template's. This search is usually
# written out by hand wherever it is needed, and separately for lookup and for
# listing.
#
# `MergedFilesystem` combines its members into one filesystem. Each name comes
# from the first member that contains it, and directories are merged.

#: hide
system, user = scratch("system"), scratch("user")

#: all
#: show
write(joinpath(system, "editor.toml"), "tabs = 8\n");
write(joinpath(system, "theme.toml"), "dark = false\n");
write(joinpath(user, "theme.toml"), "dark = true\n");
places = [user, system];
jails = map(places) do place
    JailedFilesystem(LocalFilepath(place))
end;

#: base
function lookup(name)
    for place in places
        file = joinpath(place, name)
        isfile(file) && return read(file, String)
    end
end
lookup("theme.toml")
lookup("editor.toml")
sort!(unique!(reduce(vcat, map(readdir, places))))
#: paths
settings = root(MergedFilesystem(jails...));
read(p"$settings/theme.toml", String)
read(p"$settings/editor.toml", String)
readdir(settings)

#: full
# Layers can be combined, because each layer is itself a filesystem. A merged
# filesystem is read-only. Putting a copy-on-write layer over it makes it
# writable, with the changes stored separately. `OverlayFilesystem` builds this
# combination, which is what container images use.

#: full
changes = MemoryFilesystem();
overlay = root(OverlayFilesystem(changes, jails...));
write(p"$overlay/editor.toml", "tabs = 4\n");
read(p"$overlay/editor.toml", String), read(p"$settings/editor.toml", String)

# !!! practice "In practice"
#     Julia's depots are searched in this way, and the search loop is
#     repeated at each place that needs a lookup
#     ([`base/loading.jl`](https://github.com/JuliaLang/julia/blob/c769e659c441ccb3f26352557cf13cfb81409b5e/base/loading.jl#L1389-L1398)).
#     By convention the first depot is the writable one, which is
#     [explained to users on Discourse](https://discourse.julialang.org/t/93428). {bug} Pkg
#     can select an environment from a read-only depot later in the list and
#     then fail to write to it
#     ([Pkg.jl#3240](https://github.com/JuliaLang/Pkg.jl/issues/3240), open
#     since 2022).

#: full
# ## Ignore files
#: about correctness ergonomics
#: brief
# `FilteredFilesystem` hides the files that a project's ignore files exclude.
# Any code that walks it sees the filtered view.

#
# Tools that walk a project, such as formatters, search tools and packagers,
# should skip the files that the project ignores. An ignore file applies to its
# own directory and everything below it, so a correct walk has to apply the
# rules of every ignore file along the way. A common shortcut is to read only
# the top-level ignore file, which gives wrong results when a subdirectory has
# its own.
#
# `FilteredFilesystem` wraps a filesystem and reads the ignore files itself. The
# example project has an ignore file at its top and another in `src`, where
# `tables.jl` and `keep.jl` are both in `src/generated`.

#: hide
repo = scratch("repo")
foreach(sub -> mkpath(joinpath(repo, sub)), ("src/generated", "build"))
foreach(file -> write(joinpath(repo, file), ""), ("main.jl", "scratch.jl", "src/a.jl", "src/generated/tables.jl", "src/generated/keep.jl", "build/out.jl"))
write(joinpath(repo, ".gitignore"), "build\nscratch.jl\n")
write(joinpath(repo, "src", ".gitignore"), "generated/*\n!generated/keep.jl\n")
repopath = LocalFilepath(repo)

#: show
print(read(p"$repopath/.gitignore", String))
print(read(p"$repopath/src/.gitignore", String))

#: base
function sources(dir::String)
    rules = readlines(joinpath(dir, ".gitignore"))
    ignored = filter(!isempty, rules)
    found = String[]
    for (at, dirs, files) in walkdir(dir)
        filter!(name -> name ∉ ignored, dirs)
        for file in files
            file ∉ ignored && endswith(file, ".jl") &&
                push!(found, file)
        end
    end
    sort!(found)
end
sources(repo)
#: paths
function source(entry::Path)
    name = String(basename(entry))
    filter(endswith(".jl"), [name])
end
sources(dir::Path) = sort!(mapreducepath(
    _ -> String[], source, vcat, dir))
fs = filesystem(repopath);
filteredfs = FilteredFilesystem(fs);
here = convert(PosixPath, repopath);
filtered = FilePath(filteredfs, here);
sources(filtered)

#: standard
# `tables.jl` is excluded by the ignore file in `src`, which the Base version
# did not read. With `FilteredFilesystem`, the filtering applies to any code
# that walks the filesystem. The `sources` function contains no ignore-file
# logic: given the unfiltered path, it returns every Julia file.

#: full
sources(repopath)

# ## A tar archive
#: about ergonomics performance
#: brief
# `TarFilesystem` reads a tar archive as a filesystem, without extracting it.

#
# An archive contains a tree of files. If the local disk is the only filesystem,
# reading a file from an archive means extracting the archive to disk first and
# removing the files afterwards. `TarFilesystem` presents the archive as a
# filesystem, so code that reads files can read from it directly. The example
# counts the lines of one file in a tar archive of Julia's `base` directory.

#: hide
archive = joinpath(scratch("archive"), "base.tar")

#: show
run(`tar -cf $archive -C $basedir .`);
tarball = open(archive);
tarfs = Paths.TarFilesystem(tarball);
base = root(tarfs);
length(readdir(base))
filesize(p"$base/Base.jl")
census(base)
close(tarball)

# The archive is listed and read like a directory, and `census` gives the same
# result as for the directory on disk.

#: all
#: measure Count the lines of a file in an archive
#: base
mktempdir() do dir
    run(`tar -xf $archive -C $dir`)
    countlines(joinpath(dir, "Base.jl"))
end
#: paths
open(archive) do io
    tarfs = Paths.TarFilesystem(io)
    open(countlines, p"$tarfs/Base.jl")
end

# !!! practice "In practice"
#     Extracting a single member of a tar archive to a stream, without writing
#     to disk, has been requested for Tar.jl since 2021
#     ([Tar.jl#122](https://github.com/JuliaIO/Tar.jl/issues/122)). A discussion
#     about adding a virtual filesystem to Julia itself was opened in 2025
#     ([julia#59945](https://github.com/JuliaLang/julia/issues/59945)).

#: full
# ## Counting operations
#: about performance
#: brief
# `CountingFilesystem` counts the operations sent to the filesystem under it. It
# shows that a walk using handles looks up each directory once.

#
# On a local disk, resolving a path from the root is cheap. On a remote
# filesystem such as an object store, every operation is a network request, and
# unnecessary requests account for most of the cost.
#
# `CountingFilesystem` is a layer that counts the operations sent to the
# filesystem under it, and records whether each one started from the root or
# from a handle. In this example it wraps an in-memory tree that is four
# directories deep, with five files in each directory.

#: all
#: show
store = root(MemoryFilesystem());
let dir = p"$store/top"
    mkdir(dir)
    for level in ["a", "b", "c", "d"]
        dir = p"$dir/$level"
        mkdir(dir)
        foreach(name -> write(p"$dir/$name", "x"), ["1", "2", "3", "4", "5"])
    end
end
counting = Paths.CountingFilesystem(filesystem(store));
mapreducepath(_ -> 1, +, p"$counting/top")
counting.calls

# Each key is an operation and whether it started from the root. The walk
# visited 25 entries and made one lookup from the root, for the starting
# directory. Every other operation used a handle that was already open. A walk
# that joins names and resolves each full path makes the filesystem traverse the
# directories again for every entry.
#
# !!! practice "In practice"
#     {bug} `readdir` on an `S3Path` that contained nine objects took
#     "371.723262 seconds", compared with two seconds for the AWS command line.
#     The implementation fetched every key under the prefix and then filtered
#     them ([AWSS3.jl#147](https://github.com/JuliaCloud/AWSS3.jl/issues/147)).
