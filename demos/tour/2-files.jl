# # Paths to files
#: brief
# A path created with `p"..."` belongs to the local filesystem, and Base's file
# functions accept it.

#
# A pure path only describes a location. To read or write files, a path has to
# belong to a filesystem. The paths created with `p"..."` in the previous
# chapter already do: each one is a pure path combined with the local
# filesystem. `LocalFilepath(text)` makes such a path from a string, and
# `FilePath(fs, path)` puts a pure path in any filesystem.

# ## File operations
#: about ergonomics
#: brief
# The usual calls work unchanged: `read`, `write`, `isfile`, `readdir` and the
# rest. A path converts to a string where one is needed.

#
# The file functions are the ones from Base, with methods for paths.

#: hide
project = LocalFilepath(scratch("project"))

#: all
#: show
project
notes = p"$project/notes.txt"
write(notes, "remember the milk\n")
read(notes, String)
isfile(notes), filesize(notes)
mkdir(p"$project/src");
touch(p"$project/src/main.jl");
readdir(project)

# A function that works on files declares its argument as `Path`. That covers
# every path that belongs to a filesystem, and every handle (see the
# [next chapter](#handles)).
# Where a string is required, such as in a command, a call to a C library or a
# log message, a path converts to one.

wordcount(file::Path) = length(split(read(file, String)))
wordcount(notes)
readchomp(`wc -c $notes`)
"Wrote $notes"

#: full
# As in Base, asking whether a missing path is a file is not an error. Asking
# for its size, or reading it, is.

#: full
isfile(p"$project/missing.txt")
#: full
#: show throws
filesize(p"$project/missing.txt")

# ## Listing a directory
#: about performance
#: brief
# `children` returns directory entries that include each entry's type, so
# finding the subdirectories does not need a `stat` call per entry.

#
# `readdir(dir)` returns names. To find which names are directories, each name
# is joined to the directory and passed to `isdir`, which makes one `stat` call
# per entry. The operating system reported each entry's type when it listed the
# directory, but `readdir(dir)` discards it.
#
# `children` returns entries, and each entry keeps the type that the listing
# reported. Julia 1.14 adds `readdir(dir, DirEntry)`, which does the same for
# string paths. Both Base forms are compared below.

#: all
stdlib = normpath(Sys.BINDIR, "..", "share", "julia", "stdlib",
                  "v$(VERSION.major).$(VERSION.minor)");
stdlibpath = LocalFilepath(stdlib);

# An entry is a path. It can be passed to `isdir`, `read` or any function that
# takes a `Path`, without being joined onto its directory first.

entry = first(children(stdlibpath));
basename(entry), isdir(entry)

#: all
#: measure List the directories in a directory
#: base
[name for name in readdir(stdlib)
     if isdir(joinpath(stdlib, name))]
#: paths
[basename(entry)
     for entry in children(stdlibpath)
     if isdir(entry)]

#: measure List the directories, from entries
#: base
[basename(entry)
     for entry in readdir(stdlib, DirEntry)
     if isdir(entry)]
#: paths
[basename(entry)
     for entry in children(stdlibpath)
     if isdir(entry)]

# The first Base form makes a `stat` call for each name. The second, like
# `children`, uses the type that the listing reported.
#
# !!! practice "In practice"
#     {bug} Path completion in the REPL spent much of its time in `stat` calls,
#     one for each name returned by `readdir`
#     ([julia#53153](https://github.com/JuliaLang/julia/issues/53153)). Base
#     first added an internal `_readdirx` that returns entries
#     ([julia#53377](https://github.com/JuliaLang/julia/pull/53377)), and made
#     it public in Julia 1.14
#     ([julia#55358](https://github.com/JuliaLang/julia/pull/55358)).
#     `readdir(dir)` still returns names, because existing code depends on it.
#
#     {full} {bug} The `stat` calls cost more over a network: one user reported that
#     separating files from folders on a Windows network share was
#     [67 times slower](https://discourse.julialang.org/t/96436) than the same
#     listing on Linux. {bug} Users often ask why `readdir` returns names that
#     have to be joined back onto the directory
#     ([Discourse 15274](https://discourse.julialang.org/t/15274),
#     [StackOverflow 57764788](https://stackoverflow.com/q/57764788), about
#     5,000 views each). A `join` keyword was added to `readdir`, but `walkdir`
#     still returns names.

# ## Folding a directory tree
#: about ergonomics performance
#: brief
# `mapreducepath` folds a directory tree: one function gives a value for each
# entry, and another combines the values. Each entry is reached from its
# directory, not by its full path.

#
# `walkdir` has the same problem as `readdir` at every level of the tree. It
# returns names. Each name is joined into a full path, and the operating system
# resolves that path from the root, one directory at a time, even though the
# containing directory was open a moment earlier.
#
# `mapreducepath` folds the tree instead. It takes a function that gives a value
# for each entry and a function that combines two values. With one function for
# every entry, the first call below counts the entries under Julia's `share`
# directory. Given two functions, the first applies to each directory and the
# second to every other entry, so the second call counts only the directories.

#: all
share = normpath(Sys.BINDIR, "..", "share", "julia");
sharepath = LocalFilepath(share);

#: show
mapreducepath(_ -> 1, +, sharepath)
mapreducepath(_ -> 1, _ -> 0, +, sharepath)

# The functions receive directory entries. An entry already knows whether it is
# a file or a directory, and it is accessed relative to its open directory. The
# next example sums the size of every file.

#: all
#: measure Sum the sizes of the files in a tree
#: base
total = 0
for (dir, _, files) in walkdir(share)
    for file in files
        total += filesize(joinpath(dir, file))
    end
end
total
#: paths
bytes(entry::Path) =
    if isfile(entry) filesize(entry) else 0 end
mapreducepath(_ -> 0, bytes, +, sharepath)

#: full
# Other aggregates have the same shape. This one finds the most recent
# modification time in the tree.

#: full
#: measure Find the newest modification time in a tree
#: base
newest = 0.0
for (dir, _, files) in walkdir(share)
    for file in files
        modified = mtime(joinpath(dir, file))
        newest = max(newest, modified)
    end
end
newest
#: paths
mapreducepath(_ -> 0.0, mtime, max, sharepath)

#: full
# The `ignore` keyword skips entries, and an ignored directory is not entered.
# With `walkdir`, the same is done by removing names from `dirs` while the loop
# is running. The next example collects the Julia source files and skips
# directories named `test`. `joinpath(entry)` gives an entry's path.

#: full
#: base
function sources(dir::String)
    found = String[]
    for (root, dirs, files) in walkdir(dir)
        filter!(!=("test"), dirs)
        for file in files
            endswith(file, ".jl") &&
                push!(found, joinpath(root, file))
        end
    end
    found
end
length(sources(share))
#: paths
isjulia(entry::Path) = endswith(basename(entry), ".jl")
source(entry::Path) = if isjulia(entry)
    [String(joinpath(entry))]
else
    String[]
end
istest(entry::Path) = basename(entry) == "test"
sources(dir::Path) = mapreducepath(
    _ -> String[], source, append!, dir;
    ignore = istest)
length(sources(sharepath))

#: full
#: measure Collect source files, skipping test directories
#: base
sources(share)
#: paths
sources(sharepath)

#: full
# The longest form takes four functions: one for a directory, one for any other
# entry, one that merges a directory's value with the reduced value of its
# entries, and one that reduces the values of those entries. This can compute
# the depth of the tree, which cannot be done by combining values two at a time.

#: full
deepest(depths) = maximum(depths; init = 0)
mapreducepath(_ -> nothing, _ -> 1, (_, below) -> below + 1, deepest, sharepath)

# A fold cannot stop early, it visits entries in no particular order, and it
# does not pass the depth to the functions.

#: full
# ## Common operations
#: about performance

#
# Most common file operations are a single system call. For these, a path should
# cost the same as a string. The comparisons below use a small file in a
# temporary directory.

#: hide
dir = scratch("everyday")

#: show
content = "x"^512;
file = joinpath(dir, "data.txt");
write(file, content);
filepath = LocalFilepath(file);
dirpath = parent(filepath);
missingfile, missingpath = joinpath(dir, "missing"), p"$dirpath/missing";
sub, subpath = joinpath(dir, "sub"), p"$dirpath/sub";
out, outpath = joinpath(dir, "out.txt"), p"$dirpath/out.txt";

#: measure Ask whether a file exists
#: base
isfile(file)
#: paths
isfile(filepath)

#: measure Ask whether a missing file exists
#: base
isfile(missingfile)
#: paths
isfile(missingpath)

#: measure Take the size of a file
#: base
filesize(file)
#: paths
filesize(filepath)

#: measure Read a small file
#: base
read(file)
#: paths
read(filepath)

#: measure Write a small file
#: base
write(out, content)
#: paths
write(outpath, content)

#: measure List a directory
#: base
readdir(dir)
#: paths
readdir(dirpath)

#: measure Make and remove a directory
#: base
mkdir(sub); rm(sub)
#: paths
mkdir(subpath); rm(subpath)

# In each of these, the path takes about as long as the string, or less.
