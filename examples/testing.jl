"""
Testing code that works on files.

Code written for strings can only be run against the disk: each test makes a
temporary directory and removes it after. Code written for paths in general
runs as it is against a filesystem in memory.
"""
module Testing

using Paths

include("timing.jl")

function rotate(dir::String)
    isfile(joinpath(dir, "log.1")) && mv(joinpath(dir, "log.1"), joinpath(dir, "log.2"); force = true)
    isfile(joinpath(dir, "log")) && mv(joinpath(dir, "log"), joinpath(dir, "log.1"))
    touch(joinpath(dir, "log"))
end

function rotate(dir::Path)
    isfile(p"$dir/log.1") && mv(p"$dir/log.1", p"$dir/log.2"; force = true)
    isfile(p"$dir/log") && mv(p"$dir/log", p"$dir/log.1")
    touch(p"$dir/log")
end

current() = mktempdir() do dir
    write(joinpath(dir, "log"), "newest"); write(joinpath(dir, "log.1"), "older")
    rotate(dir)
    (read(joinpath(dir, "log.1"), String), read(joinpath(dir, "log.2"), String), filesize(joinpath(dir, "log")))
end

function proposed()
    dir = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    write(p"$dir/log", "newest"); write(p"$dir/log.1", "older")
    rotate(dir)
    (read(p"$dir/log.1", String), read(p"$dir/log.2", String), filesize(p"$dir/log"))
end

demonstrate() = (; agree = current() == proposed(), current_ms = fastest(current), proposed_ms = fastest(proposed))

end
