"""
The directories within a directory.

`readdir` gives names alone, so finding which are directories asks the system
about each in turn. The system had said as much when it listed them, and an
entry keeps what was said.
"""
module Listing

using Paths

include("timing.jl")

current(dir::String) = sort!([name for name in readdir(dir) if isdir(joinpath(dir, name))])
proposed(dir::Path) = sort!([String(basename(entry)) for entry in Paths.children(dir) if isdir(entry)])

function demonstrate()
    dir = normpath(Sys.BINDIR, "..", "share", "julia", "stdlib", "v$(VERSION.major).$(VERSION.minor)")
    path = parse(Paths.LocalFilepath, dir)
    (; entries = length(readdir(dir)), agree = current(dir) == proposed(path), current_ms = fastest(() -> current(dir)), proposed_ms = fastest(() -> proposed(path)))
end

end
