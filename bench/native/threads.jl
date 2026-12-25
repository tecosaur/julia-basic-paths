# Whether threads get in each other's way: `julia --threads=6 --project=bench/native bench/native/threads.jl`
#
# Each thread does the same operation on a file of its own, as many times as it can in a while. If nothing is shared
# then twice the threads do twice as much.

using Printf

include("harness.jl")

using Paths
using Paths: LocalFilepath

const PERIOD, ROUNDS = 1e8, 3
const NOTHING = UInt8[]

# Each with the floor's function for it, and what Paths and Base do
const OPERATIONS = ["stat" => (:stat_file, filesize, filesize),
                    "open and close" => (:open_close, path -> close(handle(path; read = true)), text -> close(open(text))),
                    "read 200 B" => (:read_file, read, read),
                    "join, no system call" => (nothing, path -> joinpath(path, PosixPath("sub")), text -> joinpath(text, "sub"))]

# How many millions of times a second `f` is called, by a thread for each of `items`
function rate(f, items)
    start = Threads.Atomic{Bool}(false)
    tasks = map(items) do item
        Threads.@spawn begin
            f(item)
            while !start[] GC.safepoint() end
            counted(f, item)
        end
    end
    sleep(0.01)
    start[] = true
    sum(fetch, tasks)
end

function counted(f::F, item) where {F}
    times, began = 0, time_ns()
    while time_ns() - began < PERIOD
        for _ in 1:20 f(item) end
        times += 20
    end
    1e3 * times / (time_ns() - began)
end

function (@main)(_)
    library = Dict(built())["floor"]
    native(symbol) = (f = dlsym(library, symbol); text -> Native(f, text, "", NOTHING, 0)())
    threads = [filter(<(Threads.nthreads()), [1, 2, 4, 8, 16, 32]); Threads.nthreads()]
    mktempdir() do root
        # A directory for each, as the kernel itself locks one that is written to
        texts = [joinpath(mkdir(joinpath(root, "d$i")), "f") for i in 1:Threads.nthreads()]
        foreach(text -> write(text, "x"^200), texts)
        paths = parse.(LocalFilepath, texts)
        rows = [(name, column, f, items) for (name, (symbol, ours, theirs)) in OPERATIONS
                for (column, f, items) in (("floor", if !isnothing(symbol) native(symbol) end, texts), ("Paths", ours, paths), ("Base", theirs, texts)) if !isnothing(f)]
        # The rows take turns, so that what slows the machine for a while is not all in one of them
        rounds = [[rate(f, items[1:n]) for n in threads] for (_, _, f, items) in rows, _ in 1:ROUNDS]
        println(rpad("millions a second", 32), join(lpad("with $n", 12) for n in threads), lpad("scaling", 10))
        found = map(rows, eachrow(rounds)) do (name, column, _, _), rates
            best = reduce((a, b) -> max.(a, b), rates)
            println(rpad(name, 24), rpad(column, 8), join(lpad(@sprintf("%.2f", value), 12) for value in best), lpad(@sprintf("%.1f×", last(best) / first(best)), 10))
            [name; column; best]
        end
        record("threads", ["operation"; "contender"; "M/s with " .* string.(threads)], found)
    end
end
