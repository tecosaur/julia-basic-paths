"""
The total size of the files beneath a directory.

`walkdir` gives names, each of which is joined to its directory and resolved
from the root again to be measured. A traversal by handles measures each entry
from the directory it was just read from.
"""
module TreeSize

using Paths

include("timing.jl")

current(dir::String) = sum((filesize(joinpath(at, file)) for (at, _, files) in walkdir(dir) for file in files); init = 0)
proposed(dir::Path) = mapreducepath(_ -> 0, entry -> if isfile(entry) filesize(entry) else 0 end, +, dir)

function demonstrate()
    dir = normpath(Sys.BINDIR, "..", "share", "julia")
    path = parse(Paths.LocalFilepath, dir)
    (; agree = current(dir) == proposed(path), current_ms = fastest(() -> current(dir)), proposed_ms = fastest(() -> proposed(path)))
end

end
