"""
Trying a change to a tree without changing the tree.

With only the disk to work on, that means copying the tree first. A
copy-on-write view takes the changes itself, and copies only what is changed.
"""
module Scratch

using Paths

include("timing.jl")

function current(dir::String)
    mktempdir() do scratch
        cp(dir, joinpath(scratch, "tree"))
        write(joinpath(scratch, "tree", "file1"), "changed")
        read(joinpath(scratch, "tree", "file1"), String), length(readdir(joinpath(scratch, "tree")))
    end
end

function proposed(dir::Path)
    view = Paths.CopyOnWriteFilesystem(Paths.JailedFilesystem(dir), Paths.MemoryFilesystem())
    tree = Paths.FilePath(view, PosixPath("/"))
    write(p"$tree/file1", "changed")
    read(p"$tree/file1", String), length(readdir(tree))
end

function demonstrate()
    mktempdir() do dir
        foreach(n -> write(joinpath(dir, "file$n"), rand(UInt8, 16_384)), 1:400)
        path = parse(Paths.LocalFilepath, dir)
        agree = current(dir) == proposed(path)
        (; files = 400, agree, untouched = filesize(joinpath(dir, "file1")) == 16_384,
           current_ms = fastest(() -> current(dir); runs = 3), proposed_ms = fastest(() -> proposed(path); runs = 3))
    end
end

end
