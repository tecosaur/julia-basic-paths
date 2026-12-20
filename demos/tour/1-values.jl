# # Pure paths
#: brief
# A pure path is an optional root followed by a sequence of segments. It can be
# split, compared and joined without accessing the filesystem. Each path has one
# form, so these operations have no special cases.

#
# This chapter covers paths on their own. A *pure* path
# is an optional root followed by a sequence of segments. It can be split,
# compared and joined without accessing the filesystem. Each path has one form,
# so two spellings of the same path are equal, and the operations on paths have
# no special cases.

# ## Path literals
#: about ergonomics
#: brief
# `p"..."` creates a path. `$` interpolates a value: another path, a string as a
# single segment, or a vector of segments.

#
# A path literal is written `p"..."`. Segments are always separated by `/`, on
# every platform. The result is a path in the local filesystem.

#: all
config = p"/etc/julia"

# `$` interpolates a value, as in a string. The value must be a path component:
# a path to start from, a string that is a single segment, or a vector of
# segments.

#: all
name, nested = "startup", ["conf.d", "local"]
p"$config/$name.jl"
p"$config/$nested/$name.jl"

# The parts of a path can be extracted. Iterating a path yields its segments,
# starting with the root if there is one.

startup = p"$config/startup.jl"
parent(startup), basename(startup)
root(startup), isabsolute(startup)
collect(startup)

# Literals are normalised: repeated and trailing separators are removed, `.`
# segments are dropped, and `..` is resolved except at the start of a relative
# path.

p"data//raw/./2024/../2025/"
p"../shared/data"

# A backslash in a literal is not an escape, so a Windows path can be pasted in
# unchanged. The `win` flag after the literal reads it as a Windows path on any
# platform (see [Paths of another platform](#paths-of-another-platform)).

p"C:\Users\ada\thesis.tex"win

# A literal can start with `~`, which is the home directory. Base does not
# expand `~` in a string.

p"~/.julia"

# In a package, a literal can start with `@`, which is the package's root
# directory, or `@.`, which is the directory of the current source file. The
# code on this page runs inside the Paths package, so here `@` is the root of
# Paths.

p"@/src/Paths.jl"
isfile(p"@/Project.toml")

#: full
# Without `@`, a package writes `joinpath(@__DIR__, "..", "Project.toml")`. That
# depends on where the source file is, so it breaks when the file is moved.
# `p"@/Project.toml"` means the same in every file of the package.

#: full
# The package's directory is found when the code is compiled. If it is inside a
# depot, the literal stores the path relative to the depot and looks the depot
# up at run time, so the path stays valid when the depot is moved. A path built
# from `@__DIR__` is fixed when the code is compiled, which is the problem that
# [RelocatableFolders.jl](https://github.com/JuliaPackaging/RelocatableFolders.jl)
# works around.

#: full
# A literal is normalised when the code is compiled, so normalising it costs
# nothing at run time, and an invalid literal is an error before the code runs.

#: full
#: show throws
p"/usr/../.."

# !!! practice "In practice"
#     {bug} In a string literal a backslash begins an escape, so a Windows path
#     pasted into one is an error or a different string. A thread about the
#     resulting "[Invalid escape sequence](https://discourse.julialang.org/t/12154)"
#     has been viewed about 16,000 times. {bug} `cd("~/Desktop")` fails,
#     because a `~` in a string is not expanded
#     ([StackOverflow 24841448](https://stackoverflow.com/q/24841448), about
#     33,000 views).
#
#     {full} {bug} Another user writes "I manually change the `\` to `/` every
#     time" ([Discourse 29204](https://discourse.julialang.org/t/29204), about
#     12,000 views).

# ## A path or its contents
#: about correctness
#: brief
# A path and a string are different types, so a function can have a method for
# each. A function that takes a string for both has to guess which it was given.

#
# Many functions accept either the name of a file or the text itself. When both
# are strings, the function has to work out which it was given, usually by
# asking whether a file of that name exists. Text that comes from outside the
# program can then name a file.

#: hide
vault = LocalFilepath(scratch("vault"))

#: all
#: show
write(p"$vault/key.txt", "the key is 1234");
## a request body, controlled by the sender
body = String(p"$vault/key.txt");

#: unlike
#: base
words(text::String) =
    split(if isfile(text) read(text, String) else text end)
words("to be or not")
words(body)
#: paths
words(text::String) = split(text)
words(file::Path) = words(read(file, String))
words("to be or not")
words(body)
words(p"$vault/key.txt")

# With Base, the request body is read as a file name and the file's contents are
# returned. With Paths, a string is always text, and a file is read only when
# the caller passes a path.
#
# Each function decides separately whether a string is a file name or text, and
# they do not agree.
#
# !!! practice "In practice"
#     {bug} `eachline(::String)` and `countlines(::String)` open the file of
#     that name. An issue about them says that "functions which so obviously
#     should be able to work on strings now can't, because the methods have
#     been implemented to work on paths instead"
#     ([julia#39254](https://github.com/JuliaLang/julia/issues/39254)). The
#     answer was to wrap the string in an `IOBuffer`. {bug} `JSON3.read`
#     accepted a string as either JSON or a file name, and read the file if one
#     with that name existed. A server that parsed a request body with it
#     returned the contents of a file named in the body, which a commenter
#     called "a pretty bad security vulnerability"
#     ([JSON3.jl#272](https://github.com/quinnj/JSON3.jl/issues/272)).
#
#     {full} {bug} In the other direction, `sha256("run.jl")` hashes the name.
#     A user whose checksum did not match found that they had "hashed the path
#     rather than the file itself"
#     ([Discourse 63023](https://discourse.julialang.org/t/63023)).
#     {bug} GeoDataFrames.jl distinguished file names from URLs and dataset
#     names by looking for a `:`, so its "File not found" check was skipped for
#     every Windows path with a drive letter
#     ([GeoDataFrames.jl#78](https://github.com/evetion/GeoDataFrames.jl/issues/78)).
#     {bug} FileIO.jl's `save` read the first bytes of a file that already had
#     the given name, to decide which format to write
#     ([FileIO.jl#132](https://github.com/JuliaIO/FileIO.jl/issues/132)).
#     Mustache.jl documents that the name in a template's partial tag "can be a
#     variable or a filename (checked with `isfile`)"
#     ([its documentation](https://jverzani.github.io/Mustache.jl/dev/)).

# ## Untrusted names
#: about correctness
#: brief
# An interpolated string must be a single segment. A string that contains a
# separator is rejected. Base's `joinpath` accepts it, and the result can be
# outside the intended directory.

#
# Path components often come from outside the program: a form field, a table
# column, a member name in an archive. Each is intended to be a single name, but
# as a string it can contain separators and `..`, and `joinpath` treats those as
# path syntax.

#: all
names = ["summary", "2024/q3", "../../etc/passwd"];

#: unlike
#: base
report(name) =
    joinpath("/srv/reports", name * ".csv")
map(report, names)
#: paths throws
report(name) = p"/srv/reports/$name.csv"
report(names[1])
report(names[2])
report(names[3])

# With Base, the third name produces a path outside `/srv/reports`. Preventing
# this needs a check at every call site. With Paths, an
# interpolated string must be a single segment. Several segments have to be
# passed explicitly, as a vector or a path.
#
# !!! practice "In practice"
#     {bug} Julia's artifact lookup joins part of the artifact name onto the
#     artifact directory without checking it, so a name that contains `..`
#     resolves outside the directory
#     ([julia#64193](https://github.com/JuliaLang/julia/issues/64193), open in
#     2026).
#
#     {full} {bug} The name of an environment, as in `@v1.12`, is joined onto
#     the depot in the same way, so `@../../outside` names a project outside
#     the depot
#     ([julia#64459](https://github.com/JuliaLang/julia/pull/64459), open in
#     2026). {bug} HTTP.jl used the file name supplied in an upload request as
#     given, until a fix that said to "never trust folder name information in
#     the filename parameter"
#     ([HTTP.jl#349](https://github.com/JuliaWeb/HTTP.jl/pull/349)).


# ## Joining absolute paths
#: about correctness
#: brief
# Joining an absolute path onto another path is an error. `joinpath` on strings
# returns the absolute path and drops its first argument.

#
# When the second argument to `joinpath` is absolute, the first argument is
# dropped. This is documented, but it causes bugs when the second argument
# comes from outside the program.

#: base
upload = "/etc/passwd";
joinpath("/srv/uploads", upload)
#: paths throws
upload = p"/etc/passwd";
joinpath(p"/srv/uploads", upload)

# With Paths, joining appends the second path to the first. An absolute path
# cannot be appended, so the call throws an error.
#
# !!! design "Design"
#     In Base and Python's `pathlib`, joining an absolute path replaces the path
#     it is joined to. This is convenient in `joinpath(pwd(), given)`, where
#     `given` may be relative or absolute. It is also how an untrusted name
#     replaces a root directory. In Paths, joining an absolute path is an error,
#     so code that wants the replacement writes it explicitly, by checking
#     `isabsolute`.
#
#     {full} Two alternatives were proposed: keep the replacing join, or offer
#     it through a keyword. Keeping it leaves the bug easy to write. A keyword
#     makes one function do two different things.
#
# !!! practice "In practice"
#     {bug} HTTP.jl's static file server joined each decoded segment of the
#     request path onto its root directory. A segment that contained a drive
#     letter or a UNC prefix replaced the root, so a request could read files
#     outside it on Windows
#     ([JLSEC-2026-612](https://security.julialang.org/advisories/JLSEC-2026-612/)).
#     The fix was a hand-written validator for segments. {bug} On Windows,
#     `joinpath` also drops its first argument when a later component contains a
#     `:` ([julia#58929](https://github.com/JuliaLang/julia/issues/58929)).


# ## A path relative to another
#: about correctness
#: brief
# `relpath` on strings uses the working directory when one of its arguments is
# relative, and nothing at the call shows it. With Paths that call is an error.

#
# `relpath(path, start)` gives `path` relative to `start`. When one of the two
# is relative, Base first makes it absolute with the working directory. The
# result then contains directory names that are in neither argument, and it
# changes with where the code is run.

#: base
builds = scratch("builds");
cd(() -> relpath("report.csv", "/srv/reports"), builds)
#: paths throws
relpath(p"report.csv", p"/srv/reports")

# With Paths the result is computed from the two paths alone. There is no
# answer when one is relative and the other absolute, so the call throws. Code
# that does mean the working directory says so with `abspath`.

cd(() -> relpath(abspath(p"report.csv"), p"/srv/reports"), LocalFilepath(builds))

# Joining the result of `relpath` back onto `start` gives `path` again. With
# strings it gives another spelling of the path, which is not equal to it.

#: standard
#: base
joinpath("/srv/reports", relpath("/srv/data/report.csv", "/srv/reports"))
#: paths
joinpath(p"/srv/reports", relpath(p"/srv/data/report.csv", p"/srv/reports"))


# ## Normalisation and equality
#: about correctness
#: brief
# Paths are normalised when they are created, so different spellings of the same
# path are equal and have the same hash.

#
# The same path can be written as text in many ways. Strings are compared
# character by character, so each spelling is a different `Dict` key and a
# different `Set` element. `normpath` removes most of the differences, but it
# has to be called at every use, and it keeps a trailing separator.

#: base
spellings = ["data/raw", "data//raw",
             "data/raw/", "./data/raw",
             "data/tmp/../raw"];
length(Set(spellings))
length(Set(map(normpath, spellings)))
"data/raw" == "data/raw/"
#: paths
spellings = [p"data/raw", p"data//raw",
             p"data/raw/", p"./data/raw",
             p"data/tmp/../raw"];
length(Set(spellings))
p"data/raw" == p"data/raw/"

# Paths are normalised when they are created, so every spelling compares equal
# and hashes the same.
#
# !!! design "Design"
#     Because a path has one form, equality is a comparison of text and `parent`
#     is always well defined.
#
#     Resolving `..` when a path is created is correct for a path treated as
#     text. It is wrong on disk when the segment before the `..` is a symbolic
#     link, because `a/../b` and `b` are then different files. Base's `normpath`
#     also resolves `..` in this way, and an open pull request removes `normpath`
#     from code loading because "lexical normalization can change which file a
#     path names"
#     ([julia#60251](https://github.com/JuliaLang/julia/pull/60251)). The
#     current position is that a pure path is text. Text whose `..` should be
#     followed on disk, such as a command-line argument, is given to the
#     filesystem before it becomes a path: `realpath(fs, text)` returns the path
#     that it leads to. This choice has been debated more than any other, and it
#     may change.
#
#     {full} The alternatives are to keep `..` as an ordinary segment until the
#     path is resolved, or to reject `..` entirely, as Haskell's `path` library
#     does. With the first, a path no longer has one form, and equality is no
#     longer a comparison of text. With the second, a path from outside the
#     program that contains `..` has to be resolved on the filesystem before it
#     can be used.
#
#     {full} A trailing separator is dropped, although `rsync` and object stores
#     give it meaning. Code that needs a directory asks for one when it takes a
#     handle, and the kernel checks this at no extra cost. A store whose keys
#     can end in `/` can define a path type that keeps the trailing separator.
#
# !!! practice "In practice"
#     {bug} On Windows, Coverage.jl reported no coverage for `src/x.jl` and full
#     coverage for `src\x.jl`, which are the same file
#     ([Coverage.jl#224](https://github.com/JuliaCI/Coverage.jl/issues/224)).
#     {bug} Whether `basename` and `dirname` should ignore a trailing separator
#     has been an open issue since 2021
#     ([julia#43137](https://github.com/JuliaLang/julia/issues/43137)). Changing
#     either function would break code that depends on the current behaviour.


# ## Containment
#: about correctness
#: brief
# `startswith` on paths compares whole segments, so `/data2` is not inside
# `/data`. On strings it compares characters, so it is.

#
# A common way to test whether a path is inside a directory is `startswith`. On
# strings this compares characters, so `/data2` counts as inside `/data`.

#: base
paths = ["/data/2024/a.csv",
         "/data2/secret.csv",
         "/data"];
map(path -> startswith(path, "/data"), paths)
#: paths
paths = [p"/data/2024/a.csv",
         p"/data2/secret.csv",
         p"/data"];
map(path -> startswith(path, p"/data"), paths)

# The call is the same. On paths, `startswith` compares whole segments.
#
# !!! practice "In practice"
#     {bug} Julia's package loader uses `startswith` on two strings to test
#     whether a project is inside the home directory, so `/root/home2/project`
#     is treated as inside `/root/home`
#     ([julia#64229](https://github.com/JuliaLang/julia/issues/64229), open in
#     2026).


#: standard
# ## Paths of another platform
#: about correctness
#: brief
# `WindowsPath` and `PosixPath` behave the same on every platform. Base's path
# functions only handle the conventions of the platform Julia is running on.

#
# Base's path functions use the conventions of the platform Julia is running on.
# On Linux, a Windows path (read from a log, a manifest or a database, for
# example) is treated as a single segment.

#: all
logged = raw"C:\Users\ada\Documents\thesis.tex";

#: unlike
#: base
basename(logged)
splitpath(logged)
#: paths
thesis = WindowsPath(logged)
basename(thesis)
collect(thesis)
parent(thesis)

# `PosixPath` and `WindowsPath` are pure path types that behave the same on
# every platform. A literal can produce either with a flag. They cannot be
# opened or read, because they do not belong to a filesystem. Paths that do are
# covered in the [next chapter](#paths-to-files).

#: full
p"C:/Users/ada"win
p"srv/reports"posix

#: standard
# ## Paths in URLs and stored files
#: about correctness
#: brief
# A path can be written out with any separator by joining its segments. A string
# path contains the separators of the platform that created it.

#
# Paths are often written into other formats: a URL, a manifest, a log that is
# read on another machine. A string path contains the separators of the platform
# it was created on. A site generated on Windows can contain links to
# `docs\api\index.html`, and a lock file written on Windows can differ from the
# same lock file written on Linux.
#
# This page was not built on Windows, so the Base example starts from the string
# that Windows would produce.

#: all
built, site = raw"docs\api\index.html", "https://example.org/";

#: unlike
#: base
site * built
## the fix, needed wherever a path is written out
site * replace(built, '\\' => '/')
#: paths
page = WindowsPath(built)
site * join(page, '/')

# A path's segments do not depend on the platform's separator. Code that writes
# a path out chooses the separator at that point.

#: full
# The segments can also be stored as a `PosixPath` and turned back into the same
# `WindowsPath`.

#: full
stored = PosixPath(collect(page))
WindowsPath(collect(stored)) == page

# !!! practice "In practice"
#     {bug} Documenter.jl fixed backslashes in the links it generates on Windows
#     in 2016
#     ([Documenter.jl#330](https://github.com/JuliaDocs/Documenter.jl/pull/330))
#     and {bug} again in 2017
#     ([Documenter.jl#434](https://github.com/JuliaDocs/Documenter.jl/pull/434)),
#     and {bug} a third report from 2024 is still open
#     ([Documenter.jl#2387](https://github.com/JuliaDocs/Documenter.jl/issues/2387)).
#     {bug} Pkg includes backslashes in a manifest's hash, so a manifest
#     resolved on Windows is always out of date on other systems
#     ([Pkg.jl#4914](https://github.com/JuliaLang/Pkg.jl/issues/4914), 2026).
#
#     {full} {bug} Franklin.jl writes backslashes into its search index
#     ([Franklin.jl#553](https://github.com/JuliaDocs/Franklin.jl/issues/553)).
#     {bug} Registrator.jl wrote them into the registry
#     ([Registrator.jl#222](https://github.com/JuliaRegistries/Registrator.jl/issues/222)).

#: full
# ## The cost of a path
#: about performance
#: brief
# A path takes two words of memory. It is validated once, when it is created,
# and most operations on it are several times faster than the string
# equivalents.

#
# A path stores its text and two positions in it, where its root ends and where
# its last segment begins. That is two words in total, so it uses about as much
# memory as a string. Creating a path from a string validates
# and normalises it once. Later operations do less work than the string
# functions, which search for separators on each call.

#: all
text, dir, file = "/srv/reports/2024/summary.csv", "/srv/reports", "summary.csv";
path, pathdir, pathfile = PosixPath(text), PosixPath(dir), PosixPath(file);

#: measure Make a path from a string
#: base
normpath(text)
#: paths
PosixPath(text)

#: measure Join a name onto a directory
#: base
joinpath(dir, file)
#: paths
joinpath(pathdir, pathfile)

#: measure Take the parent
#: base
dirname(text)
#: paths
parent(path)

#: measure Take the last segment
#: base
basename(text)
#: paths
basename(path)

#: measure Split into segments
#: base
splitpath(text)
#: paths
collect(path)

#: measure Test for a prefix
#: base
startswith(text, dir)
#: paths
startswith(path, pathdir)

# The first row is the cost of creating a path; `normpath` is the closest
# equivalent in Base. In the last row the two take about the same time. The path
# version also checks that the prefix ends at a segment boundary, which the
# string version does not (see [Containment](#containment)).
