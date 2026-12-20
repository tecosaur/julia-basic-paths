# # Handles
#: brief
# A path is a location that is looked up each time it is used. A handle refers
# to the file or directory itself, and keeps referring to it if the file is
# renamed. A check and the action after it then apply to the same file.

#
# A path is a location. Each time it is used, the operating system looks it up
# again, and the result can differ from the last time. A *handle* refers to the
# file or directory that was found. It keeps referring to the same file if the
# file is renamed or moved.
#
# On the local filesystem, a handle holds a file descriptor. Other filesystems
# use their own equivalent, as described in
# [later chapters](#other-filesystems).

# ## Taking a handle
#: about ergonomics
#: brief
# `handle` resolves a path once. A handle supports the same queries as a path.
# A literal that begins with a handle to a directory, `p"$dir/..."`, is resolved
# from that directory. A function written for `Path` takes a path or a handle.

#
# `handle` resolves a path and returns a handle. A handle supports the same
# queries as a path, and they do not look the path up again.

#: hide
work = LocalFilepath(scratch("handles"))

#: all
#: show
write(p"$work/settings.toml", "level = 3\n");
mkdir(p"$work/logs");
write(p"$work/logs/today.log", "started\n");
settings = handle(p"$work/settings.toml")
isfile(settings), filesize(settings)
read(settings, String)

# A handle to a directory can be the starting point for relative paths. A path
# literal can start with a handle, as it can with a path. The rest of the
# literal is resolved from that directory.

#: all
logs = handle(p"$work/logs")
today = p"$logs/today.log";
read(today, String)

# A function written for `Path` accepts all three: a path, a handle, or a path
# relative to a handle. One method covers them. Inside the function, `handle`
# returns a handle for any of the three.

#: all
wordcount(file::Path) = length(split(read(file, String)))
wordcount(p"$work/settings.toml")
wordcount(settings)
wordcount(today)

#: full
# If the directory is renamed, its old path no longer exists, but the handle
# still refers to the same directory.

#: full
mv(p"$work/logs", p"$work/archive");
read(today, String)
isdir(p"$work/logs")

# Opening a handle gives one of Julia's `IO` streams, as opening a path does.
# Reading from a given position, without a stream, would suit handles better,
# and is [set out as a later step](https://public.tecosaur.net/JuliaPaths.html).

# !!! design "Design"
#     If paths and handles were unrelated types, each function would need two
#     methods, and many authors would write only the one for paths. With a
#     shared supertype, one method covers both: a handle is used directly, and
#     a path is resolved.
#
#     {full} The proposed alternative was to have no shared type: one method for
#     handles, and a second for paths that resolves the path and calls the
#     first. A package that wrote only one would not work with a package that
#     wrote only the other.

# ## The same file
#: about correctness
#: brief
# `samefile` on two handles tests whether they refer to the same file, whatever
# paths were used to reach it. Here `current` is a symbolic link to the file and
# `backup` is a hard link to it.

#
# Comparing two paths compares their text. It does not show whether they refer
# to the same file, because one file can have several paths: through a symbolic
# link, through a hard link, or with different letter case on Windows and macOS.
# This causes bugs in caches keyed by path, and in checks that a file is the
# expected one.
#
# In this example, `current` is a symbolic link to `settings.toml` and `backup`
# is a hard link to it.

#: hide
links = LocalFilepath(scratch("links"))

#: all
#: show
write(p"$links/settings.toml", "level = 3\n");
symlink(p"settings.toml", p"$links/current");
hardlink(p"$links/settings.toml", p"$links/backup");
config = String(p"$links/settings.toml");
current = String(p"$links/current");
backup = String(p"$links/backup");

#: base
config == current
realpath(config) == realpath(current)
realpath(config) == realpath(backup)
#: paths
file = handle(p"$links/settings.toml");
samefile(file, handle(p"$links/current"))
samefile(file, handle(p"$links/backup"))

# `realpath` resolves the symbolic link, but it cannot tell that a hard link is
# the same file. `samefile` compares the files that the two handles refer to, so
# it finds both.

#: full
# Base also has `samefile` for two path strings, although most code uses `==`.
# On strings it reports what the two names refer to at the time of the call.
# Handles keep referring to the same files afterwards:

#: full
held = handle(p"$links/settings.toml");
mv(p"$links/settings.toml", p"$links/settings.old");
samefile(held, handle(p"$links/backup"))

# !!! practice "In practice"
#     {bug} Revise.jl looked up cached source using a path that it rebuilt
#     itself. The lookup matched "by exact string equality", so it failed
#     "across symlinks, path separators, or drive-letter case"
#     ([Revise.jl#1039](https://github.com/timholy/Revise.jl/pull/1039), 2026).
#     {bug} To decide which source files to track coverage for, Julia compares
#     their paths with the tracked directory as text. On macOS, where `/var` is
#     a link to `/private/var`, no coverage was written
#     ([julia#52458](https://github.com/JuliaLang/julia/issues/52458), open
#     since 2023).
#
#     {full} {bug} On Windows, CondaPkg.jl rebuilt its environment on every
#     start, because one side of a comparison had `c:\` and the other had `C:\`
#     ([CondaPkg.jl#166](https://github.com/JuliaPy/CondaPkg.jl/issues/166)).
#     {bug} An issue open since 2017 says that path equality should depend "on
#     the file system, not on the OS"
#     ([LanguageServer.jl#217](https://github.com/julia-vscode/LanguageServer.jl/issues/217)).
#     {bug} For a project reached through a symbolic link, Pkg
#     writes caches under the link's target, and the loader rejects each one
#     "because it is for file `real/Proj/src/Proj.jl` not file
#     `link/Proj/src/Proj.jl`"
#     ([Pkg.jl#4957](https://github.com/JuliaLang/Pkg.jl/issues/4957), open in
#     2026).

# ## Check, then use
#: about correctness
#: brief
# With a handle, a check and the read after it use one file. With a path, the
# check and the read each look the path up, and the file can be replaced in
# between. Here `swap` replaces `settings` with a link to a secret file after
# the check.

#
# Checking a file and then using it by path looks the path up twice. Between the
# two lookups the file can be replaced, for example with a symbolic link to a
# file that the check would have rejected. This is a well-known class of
# security bug (time of check to time of use, or TOCTTOU) in programs that
# handle files on behalf of other users.
#
# In the example, `between` represents another process acting between the check
# and the use.

#: hide
vault = scratch("vault")

#: show
write(joinpath(vault, "secret"), "the secret");
function reset()
    rm(joinpath(vault, "settings"); force = true)
    write(joinpath(vault, "settings"), "trusted")
end
function swap()
    rm(joinpath(vault, "settings"))
    symlink(joinpath(vault, "secret"), joinpath(vault, "settings"))
end
vaultpath = LocalFilepath(vault);

#: base
function careful(path, between)
    isfile(path) && !islink(path) || return
    between()
    read(path, String)
end
reset();
careful(joinpath(vault, "settings"), swap)
#: paths
function careful(path::Path, between)
    file = handle(path; follow = false)
    isfile(file) || return
    between()
    read(file, String)
end
reset();
careful(p"$vaultpath/settings", swap)

# With a handle there is only one lookup, so the check and the read apply to the
# same file. Changing what the path refers to afterwards has no effect.
# `follow = false` takes a handle to a symbolic link itself, not to its target,
# so a link is not mistaken for a file.
#
# !!! design "Design"
#     Operations on a path are not discouraged. A single
#     `read(path)` has no earlier check that could be out of date, and `stat`
#     on a path is one system call, the same as for a string. A handle matters
#     when a file is used more than once.
#
#     {full} Rejecting filesystem calls on paths, or warning about them, was
#     considered as a way to encourage handles. It would penalise scripts and
#     single calls, which are already correct.
#
# !!! practice "In practice"
#     {bug} Base's `mv` checks that the destination does not exist and then
#     moves the file. A comment in its source says "This check currently has
#     TOCTTOU issues"
#     ([`base/file.jl`](https://github.com/JuliaLang/julia/blob/c769e659c441ccb3f26352557cf13cfb81409b5e/base/file.jl#L557)).

# ## Working directories
#: about correctness
#: brief
# A directory handle works as a working directory for one task. `cd` changes the
# working directory of the whole process. Here `together` runs two tasks, and
# each reads the file `name` from its own directory.

#
# Relative paths are resolved against the working directory, and a process has
# only one. `cd(f, dir)` changes it for the duration of `f`, and the change
# applies to every task and thread. In the example, two tasks each call `cd(f,
# dir)` and then read a file by a relative path. The first task reads the file
# in the second task's directory. When the first call returns it restores the
# original directory, so the second task's read fails. Overlapping calls can
# also leave the process in the wrong directory after both have returned.

#: hide
rooms = map(scratch, ("first", "second"))

#: show
foreach(room -> write(joinpath(room, "name"), basename(room)), rooms);
roompaths = map(LocalFilepath, rooms);
function attempt(f, input)
    try
        f(input)
    catch err
        "failed: " * sprint(showerror, err)
    end
end
## on one thread, so that the tasks interleave the same way each time
together(f, inputs) =
    map(fetch, [@async(attempt(f, input)) for input in inputs])

#: base
whoami(dir) = cd(dir) do
    yield() # another task runs here
    read("name", String)
end
together(whoami, rooms)
#: paths
function whoami(here::Path)
    yield()
    read(p"$here/name", String)
end
together(whoami, map(handle, roompaths))

# A directory handle is a value, so each task can have its own and pass it to
# the code that needs it.
#
# !!! practice "In practice"
#     {bug} A Discourse thread from 2025 asks
#     "[Is there any way to use cd with multithreading?](https://discourse.julialang.org/t/133984)". The
#     suggested workaround was to keep a directory in a variable and join it
#     onto every path by hand. {bug} Pluto.jl has an open issue to warn users
#     about `cd`, "because it causes so many problems"
#     ([Pluto.jl#1288](https://github.com/JuliaPluto/Pluto.jl/issues/1288)).
#
#     {full} {bug} Pluto.jl later removed one of its own uses of `cd`, because it
#     affected other notebooks
#     ([Pluto.jl#3395](https://github.com/JuliaPluto/Pluto.jl/pull/3395)), and
#     {bug} PlutoSliderServer.jl removed one that affected other tasks
#     ([PlutoSliderServer.jl#192](https://github.com/JuliaPluto/PlutoSliderServer.jl/pull/192)).
#     {bug} The same relative string can name different files, depending on
#     the code that reads it. `@everywhere include("MyMod.jl")` reads the file
#     "relative to the script/file" on the main process and "relative to the current working
#     directory" on workers
#     ([julia#27429](https://github.com/JuliaLang/julia/issues/27429)). {bug}
#     For the same reason `isfile(fi)` can be true while `include(fi)` fails
#     ([Discourse 26578](https://discourse.julialang.org/t/26578)).


#: full
# ## Exclusive creation
#: about correctness
#: brief
# `open` with `exclusive = true` creates a file only if it does not exist, as
# one operation. Checking for the file and then writing it is two operations.

#
# Lock files, job claims and cache entries should each be created by exactly one
# of the processes that try. Checking that the file does not exist and then
# writing it is two operations, and two processes can both pass the check before
# either writes.

#: hide
claims = LocalFilepath(scratch("claims"))

#: all
#: show
lockfile = String(p"$claims/lock.base");

#: unlike
#: base
## both look
free = (!ispath(lockfile), !ispath(lockfile))
## both write
foreach(("first", "second")) do who
    write(lockfile, who)
end
read(lockfile, String)
#: paths throws
function claim(who)
    lock = open(p"$claims/lock"; write = true,
                create = true, exclusive = true)
    write(lock, who)
    close(lock)
end
claim("first");
claim("second")
read(p"$claims/lock", String)

# Opening with `exclusive = true` is a single operation, and the operating
# system lets only one process succeed. Base's `open` does not have this option.
#
# !!! practice "In practice"
#     {bug} `tempname` returns a name that was unused when it was called.
#     Creating a file with that name afterwards is the same two-step pattern.
#     An issue open since 2021 asks for Julia's own tests to stop using it
#     ([julia#43597](https://github.com/JuliaLang/julia/issues/43597)).


#: full
# ## Atomic replacement
#: about correctness
#: brief
# `rename` replaces a file as one operation, or fails. `mv` copies the file when
# it cannot rename, and does not report that it did.

#
# Overwriting a file in place truncates it and then writes the new contents. A
# reader that opens the file in between sees a partial file, and a crash at that
# point leaves one. The standard fix is to write the new contents to a temporary file in the same
# directory and then rename it over the original, because a rename is a single
# operation.
#
# The rename is usually done with `mv`. When `mv` cannot rename, for example
# because the temporary file is on a different filesystem (which is common for
# files from `tempname()`), it copies the file instead, without reporting that
# it has. The copy is not atomic. `rename` is a separate function that either
# renames or throws an error.

#: hide
web = LocalFilepath(scratch("web"))

#: all
#: show
write(p"$web/index.html", "old");
function publish(file::Path, content)
    dir = handle(parent(file))
    staged, name = p"$dir/.staged", basename(file)
    open(io -> write(io, content), staged; write = true, create = true, exclusive = true)
    Base.rename(staged, p"$dir/$name")
end
publish(p"$web/index.html", "new");
read(p"$web/index.html", String), readdir(web)

# `publish` writes the new contents to a staged file in the same directory, and
# then renames it over the original.

#: full
# The staged file and the destination are both opened relative to one directory
# handle, so they are in the same directory even if that directory is renamed in
# the meantime. Renaming a file from a different filesystem, here one in memory,
# is an error:

#: full
elsewhere = root(MemoryFilesystem());
write(p"$elsewhere/staged", "newer");
#: full
#: show throws
Base.rename(p"$elsewhere/staged", p"$web/index.html")

#: full
# `rename` also accepts `replace = false`, which fails if the destination
# exists. With it, a complete file can be put in place only if nothing is there
# yet, as one operation.

#: full
#: show throws
write(p"$web/draft", "another");
Base.rename(p"$web/draft", p"$web/index.html"; replace = false)

# ## The cost of a handle
#: about performance
#: brief
# Operations relative to a directory handle do not resolve the directory's path
# again.

#
# Each use of a path is resolved from the root, one directory at a time.
# Operations relative to a directory handle start from that directory, so
# repeated operations in a deeply nested directory do less work.

#: hide
top = scratch("deep")

#: all
#: show
deep = mkpath(joinpath(top, "a", "b", "c", "d", "e", "f", "g", "h"));
names = ["file$n" for n in 1:50];
foreach(name -> write(joinpath(deep, name), "x"^64), names);
deeppath = LocalFilepath(deep);
deephandle = handle(deeppath);

#: all
#: measure Read fifty files from a deep directory
#: base
sum(names) do name
    length(read(joinpath(deep, name)))
end
#: paths
sum(names) do name
    length(read(p"$deephandle/$name"))
end

#: measure Size fifty files in a deep directory
#: base
sum(name -> filesize(joinpath(deep, name)), names)
#: paths
sum(name -> filesize(p"$deephandle/$name"), names)

# Taking a handle has a cost: an `open`, and later a `close`. For a single
# operation on one file, using the path directly is faster. This is why every
# operation accepts both paths and handles.

#: measure Size one file through a handle
#: base
filesize(joinpath(deep, "file1"))
#: paths
begin
    file = handle(p"$deeppath/file1")
    size = filesize(file)
    close(file)
    size
end
