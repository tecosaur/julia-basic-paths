# # Strings as paths
#: all
# These examples use Base's functions on strings. Each gives a result, or an
# error, that was probably not intended. The linked sections show the same
# problem with Paths.

#: all
# `joinpath` treats a name from user input as a path, so the result can be
# outside the directory it was joined to. HTTP.jl's static file server could be
# made to serve files from outside its root in this way
# ([JLSEC-2026-612](https://security.julialang.org/advisories/JLSEC-2026-612/)).
# See [Untrusted names](#untrusted-names) and
# [Joining absolute paths](#joining-absolute-paths).

#: all
joinpath("/srv/reports", "../../etc/passwd")
joinpath("/srv/uploads", "/etc/passwd")

#: all
# `startswith` compares characters, so `/data2` counts as inside `/data`.
# Julia's package loader uses this test to decide whether a project is inside
# the home directory
# ([julia#64229](https://github.com/JuliaLang/julia/issues/64229)). See
# [Containment](#containment).

#: all
startswith("/data2/secret.csv", "/data")

#: all
# Two spellings of the same directory are not equal. On Windows, Coverage.jl
# reported no coverage for `src/x.jl` and full coverage for `src\x.jl`
# ([Coverage.jl#224](https://github.com/JuliaCI/Coverage.jl/issues/224)). See
# [Normalisation and equality](#normalisation-and-equality).

#: all
"data/raw" == "data/raw/"

# `eachline` treats a string as a file name, so it cannot be given text
# ([julia#39254](https://github.com/JuliaLang/julia/issues/39254)). See
# [A path or its contents](#a-path-or-its-contents).

#: show throws
collect(eachline("to be\nor not"))

#: hide
notes = scratch("notes")
touch(joinpath(notes, "monday.txt"))

# `readdir` returns names, not paths, so `isfile` does not find a file that
# `readdir` has just listed.
# This is asked about often
# ([Discourse 15274](https://discourse.julialang.org/t/15274)). See
# [Listing a directory](#listing-a-directory).

#: show
readdir(notes)
isfile(first(readdir(notes)))

# On Linux, a Windows path is treated as a single name. See
# [Paths of another platform](#paths-of-another-platform).

basename(raw"C:\Users\ada\thesis.tex")

# Two more problems need longer examples. A file can be replaced between a
# check and its use ([Check, then use](#check-then-use)), and `cd` in one task
# changes the working directory of every other task
# ([Working directories](#working-directories)).
