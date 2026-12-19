"""
Walking a project without what it ignores.

Ignore files apply to the directory they are in and everything below, so a walk
that honours them has to carry the rules down itself. The version here that
reads only the top-level file is what tends to be written, and is wrong as soon
as another directory has rules of its own. As a filesystem, the filtering is
there for any traversal.
"""
module Ignored

using Paths

function current(dir::String)
    ignored = filter(!isempty, readlines(joinpath(dir, ".gitignore")))
    names = String[]
    for (at, dirs, files) in walkdir(dir)
        filter!(name -> name ∉ ignored, dirs)
        append!(names, file for file in files if file ∉ ignored && endswith(file, ".jl"))
    end
    sort!(names)
end

proposed(dir::Path) =
    sort!(mapreducepath(_ -> String[], entry -> filter(endswith(".jl"), [String(basename(entry))]), vcat, dir))

function demonstrate()
    mktempdir() do dir
        for sub in ("src", "src/generated", "build")
            mkdir(joinpath(dir, sub))
        end
        foreach(file -> write(joinpath(dir, file), ""), ("main.jl", "scratch.jl", "src/a.jl", "src/generated/tables.jl", "src/generated/keep.jl", "build/out.jl"))
        write(joinpath(dir, ".gitignore"), "build\nscratch.jl\n"); write(joinpath(dir, "src", ".gitignore"), "generated/*\n!generated/keep.jl\n")
        filtered = Paths.FilePath(Paths.FilteredFilesystem(Paths.LocalFilesystem()), PosixPath(dir))
        (; wanted = ["a.jl", "keep.jl", "main.jl"], current = current(dir), proposed = proposed(filtered))
    end
end

end
