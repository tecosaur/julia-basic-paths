# Whether threads get in each other's way: `julia --threads=6 --project=bench/native bench/native/threads.jl`
#
# Each thread does the same operation on a file of its own, as many times as it can in a while. If nothing is shared
# then twice the threads do twice as much.

using Printf

include("harness.jl")

using Paths
using Paths: LocalFilepath

const PERIOD, ROUNDS = 0.1, 3

# How often each of `fs` was called in the period, each on a thread of its own, added up
function rate(fs::Vector)
    start = Threads.Atomic{Bool}(false)
    tasks = map(fs) do f
        Threads.@spawn begin
            f()
            while !start[] GC.safepoint() end
            counted(f)
        end
    end
    sleep(0.01)
    start[] = true
    sum(fetch, tasks)
end

function counted(f::F) where {F}
    times, began = 0, time_ns()
    while time_ns() - began < PERIOD * 1e9
        for _ in 1:20 f() end
        times += 20
    end
    times / (time_ns() - began) * 1e9
end

function (@main)(_)
    library = last(first(filter(((language, _),) -> language == "floor", built())))
    most = Threads.nthreads()
    threads = [filter(<(most), [1, 2, 4, 8, 16, 32]); most]
    mktempdir() do root
        # A directory for each, as the kernel itself locks one that is written to
        texts = map(1:most) do i
            mkdir(joinpath(root, "d$i"))
            text = joinpath(root, "d$i", "f")
            write(text, "x"^200)
            text
        end
        paths = map(text -> parse(LocalFilepath, text), texts)
        native(symbol) = text -> Native(dlsym(library, symbol), text, "", UInt8[], 0)
        rows = [("stat", "floor", native(:stat_file), texts), ("stat", "Paths", path -> () -> filesize(path), paths), ("stat", "Base", text -> () -> filesize(text), texts),
                ("open and close", "floor", native(:open_close), texts), ("open and close", "Paths", path -> () -> close(handle(path; read = true)), paths), ("open and close", "Base", text -> () -> close(open(text)), texts),
                ("read 200 B", "floor", native(:read_file), texts), ("read 200 B", "Paths", path -> () -> read(path), paths), ("read 200 B", "Base", text -> () -> read(text), texts),
                ("join, no system call", "Paths", path -> () -> joinpath(path, PosixPath("sub")), paths), ("join, no system call", "Base", text -> () -> joinpath(text, "sub"), texts)]
        println(rpad("millions a second", 32), join(lpad("$n thread$(if n > 1 "s" else "" end)", 12) for n in threads), lpad("scaling", 10))
        println('─'^(42 + 12length(threads)))
        # The rows take turns, so that what slows the machine for a while is not all in one of them
        rounds = [[rate(map(made, items[1:n])) / 1e6 for n in threads] for (_, _, made, items) in rows, _ in 1:ROUNDS]
        for (row, (name, column, _, _)) in enumerate(rows)
            rates = reduce((a, b) -> max.(a, b), rounds[row, :])
            println(rpad(name, 24), rpad(column, 8), join(lpad(@sprintf("%.2f", value), 12) for value in rates), lpad(@sprintf("%.1f×", last(rates) / first(rates)), 10))
        end
    end
end
