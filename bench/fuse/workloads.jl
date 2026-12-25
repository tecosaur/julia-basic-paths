# Time a set of workloads in several directories: `julia -t4 workloads.jl <scale> <repeats> <directory>...`
#
# Each workload is run in each directory in turn, and that `repeats` times over with the order of the directories
# moved on by one, so that what else the machine is doing falls on all of them alike. Before each run what the
# workload works on is made afresh, untimed, and afterwards it is removed.
#
# The first line printed names the workloads and the second gives the operations each makes. Each line after
# those is the number of a directory and the seconds that a run in it took, as it ends, a workload at a time. Everything here uses
# Base and plain strings, as any program would: what is measured is whatever serves a directory.

const BLOCK = 4096
const CHUNK = 1 << 20

function sequentialwrite(file::String, total::Int, piece::Int)
    data = rand(UInt8, piece)
    open(file, "w") do io
        foreach(_ -> write(io, data), 1:total ÷ piece)
    end
end

function sequentialread(file::String, piece::Int)
    buffer = Vector{UInt8}(undef, piece)
    open(file) do io
        while !eof(io)
            readbytes!(io, buffer)
        end
    end
end

function randomaccess(action, file::String, mode::String, total::Int, count::Int)
    offsets = rand(0:total ÷ BLOCK - 1, count) .* BLOCK
    open(file, mode) do io
        foreach(offset -> (seek(io, offset); action(io)), offsets)
    end
end

function concurrently(f, count::Int)
    @sync for _ in 1:count
        Threads.@spawn f()
    end
end

# How many entries `dir` has. `readdir` sorts them whatever it is told, which takes longer for names in no order.
function listed(dir::String)
    stream, count = (@ccall opendir(dir::Cstring)::Ptr{Cvoid}), 0
    while (@ccall readdir(stream::Ptr{Cvoid})::Ptr{Cvoid}) != C_NULL count += 1 end
    @ccall closedir(stream::Ptr{Cvoid})::Cint
    count
end

# The workloads, each a name, a count of operations, what makes ready for them in a directory, and what performs them there
function workloads(files::Int, big::Int)
    block, buffer, names = rand(UInt8, BLOCK), Vector{UInt8}(undef, BLOCK), ["file$n" for n in 1:files]
    tree = [joinpath(("d$(n % 7)" for n in (i, i ÷ 7, i ÷ 49))...) for i in 0:342]
    empties(dir) = foreach(name -> close(open(joinpath(dir, name), "w")), names)
    filled(dir) = foreach(name -> write(joinpath(dir, name), block), names)
    linked(dir) = (filled(dir); foreach(name -> symlink(name, joinpath(dir, name * ".link")), names))
    grown(dir) = foreach(sub -> mkpath(joinpath(dir, sub)), tree)
    leafed(dir) = (grown(dir); foreach(sub -> write(joinpath(dir, sub, "leaf"), block), tree))
    large(dir) = sequentialwrite(joinpath(dir, "big"), big, CHUNK)
    blocks(dir) = sequentialwrite(joinpath(dir, "blocks"), 200 * BLOCK, 200 * BLOCK)
    [
        ("create empty files", files, Returns(nothing), empties),
        ("write 4 KiB files", files, empties, filled),
        ("stat files", files, filled, dir -> foreach(name -> stat(joinpath(dir, name)), names)),
        ("list a large directory", 20, filled, dir -> foreach(_ -> listed(dir), 1:20)),
        ("list with types", 5 * files, filled, dir -> foreach(_ -> count(isfile, readdir(dir; join = true)), 1:5)),
        ("read 4 KiB files", files, filled, dir -> foreach(name -> read(joinpath(dir, name)), names)),
        ("open and close", files, filled, dir -> foreach(_ -> close(open(joinpath(dir, "file1"))), 1:files)),
        ("append 100 bytes", files, Returns(nothing), dir -> open(io -> foreach(_ -> (write(io, view(block, 1:100)); flush(io)), 1:files), joinpath(dir, "log"), "a")),
        ("change mode", files, filled, dir -> foreach(name -> chmod(joinpath(dir, name), 0o600), names)),
        ("set times", files, filled, dir -> foreach(name -> touch(joinpath(dir, name)), names)),
        ("rename files", files, filled, dir -> foreach(name -> Base.Filesystem.rename(joinpath(dir, name), joinpath(dir, name * ".moved")), names)),
        ("make symbolic links", files, filled, dir -> foreach(name -> symlink(name, joinpath(dir, name * ".link")), names)),
        ("read symbolic links", files, linked, dir -> foreach(name -> readlink(joinpath(dir, name * ".link")), names)),
        ("remove files", files, filled, dir -> foreach(name -> rm(joinpath(dir, name)), names)),
        ("make a directory tree", length(tree), Returns(nothing), grown),
        ("fill a directory tree", length(tree), grown, dir -> foreach(sub -> write(joinpath(dir, sub, "leaf"), block), tree)),
        ("walk a directory tree", length(tree), leafed, dir -> sum(length(found) for (_, _, found) in walkdir(dir))),
        ("remove a directory tree", length(tree), leafed, dir -> foreach(top -> rm(joinpath(dir, top); recursive = true), readdir(dir))),
        ("write sequentially, 1 MiB", big ÷ CHUNK, Returns(nothing), large),
        ("read sequentially, 1 MiB", big ÷ CHUNK, large, dir -> sequentialread(joinpath(dir, "big"), CHUNK)),
        ("read sequentially, 4 KiB", big ÷ BLOCK, large, dir -> sequentialread(joinpath(dir, "big"), BLOCK)),
        ("read at random, 4 KiB", files, large, dir -> randomaccess(io -> readbytes!(io, buffer), joinpath(dir, "big"), "r", big, files)),
        ("write at random, 4 KiB", files, large, dir -> randomaccess(io -> (write(io, block); flush(io)), joinpath(dir, "big"), "r+", big, files)),
        ("read from 4 threads, 1 MiB", 4 * (big ÷ CHUNK), large, dir -> concurrently(() -> sequentialread(joinpath(dir, "big"), CHUNK), 4)),
        ("write sequentially, 4 KiB", big ÷ 8 ÷ BLOCK, Returns(nothing), dir -> sequentialwrite(joinpath(dir, "blocks"), big ÷ 8, BLOCK)),
        ("truncate", 200, blocks, dir -> open(io -> foreach(size -> truncate(io, size * BLOCK), 200:-1:1), joinpath(dir, "blocks"), "r+")),
    ]
end

# The seconds that a workload takes in a directory of its own within a target, or `NaN` where it cannot be run there
function timed(name::String, prepare, perform, target::Int)
    dir = joinpath(TARGETS[target], "work")
    try
        mkdir(dir)
        prepare(dir)
        @elapsed perform(dir)
    catch err # what serves the directory may not support everything: such a workload is reported as untimed
        println(stderr, target, '\t', name, ": ", sprint(showerror, err))
        NaN
    finally
        rm(dir; recursive = true, force = true)
    end
end

const TARGETS = ARGS[3:end]
scale, repeats = parse(Float64, ARGS[1]), parse(Int, ARGS[2])

# What serves a directory may compile as it goes, as this does: everything is run once, small and unreported
for (name, _, prepare, perform) in workloads(20, 2 * CHUNK), target in eachindex(TARGETS)
    redirect_stderr(() -> timed(name, prepare, perform, target), devnull)
end

set = workloads(round(Int, 2000 * scale), round(Int, 128 * scale) * CHUNK)
println(join((name for (name, _, _, _) in set), '\t'))
println(join((operations for (_, operations, _, _) in set), '\t'))
for (name, _, prepare, perform) in set, repeat in 1:repeats, target in circshift(eachindex(TARGETS), repeat)
    println(target, '\t', timed(name, prepare, perform, target))
end
