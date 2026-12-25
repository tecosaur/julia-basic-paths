# Compare Paths with C, Rust, Zig, Base, and bare system calls: `julia --project=bench/native bench/native/run.jl [table...]`
#
# The tables are `names`, `files`, `streams` and `bulk`, and all of them are made if none is named. The README says
# how to read them.

using Printf, Random

include("harness.jl")
include("operations.jl")

const ROUNDS, PERIOD, SAMPLE = 5, 3e7, 3e4 # in nanoseconds

# The nanoseconds that a call of `f` takes, over `times` calls
function sample(f::F, times::Int) where {F}
    start = time_ns()
    for _ in 1:times Base.donotdelete(@noinline f()) end
    (time_ns() - start) / times
end

# How many calls last long enough for the clock to measure
function calls_for(f)
    sample(f, 1)
    times = 1
    while sample(f, times) * times < SAMPLE / 2 times *= 2 end
    times
end

# The least time in each column. They take turns, so that whatever else the machine does falls on all of them.
function compared(op::Operation, columns)
    times = Dict(column => if isonce(op) 1 else calls_for(f) end for (column, f) in columns)
    least, taken = Dict(column => Inf for (column, _) in columns), 0
    deadline = time_ns() + PERIOD * length(columns)
    while time_ns() < deadline || taken < 3
        for (column, f) in shuffle(columns)
            op.before()
            least[column] = min(least[column], sample(f, times[column]) / op.per)
            op.after()
        end
        taken += 1
    end
    least
end

function allocated(op::Operation, f::F) where {F}
    op.before()
    bytes = @allocated f()
    op.after()
    bytes / op.per
end
allocated(::Operation, ::Nothing) = nothing

# The least times of an operation, and how many times as long as the floor and the best language ours took in each round
struct Result
    op::Operation
    times::Dict{String, Float64}
    floor::Vector{Float64}
    best::Vector{Float64}
end

function Result(op::Operation, rounds)
    ours = if isnothing(op.bufferio) "Paths" else "BufferIO" end
    ratios(columns) = [round[ours] / minimum(column -> get(round, column, Inf), columns) for round in rounds if !isdisjoint(columns, keys(round))]
    Result(op, reduce(mergewith(min), rounds), ratios(["floor"]), ratios(["C", "Rust", "Zig"]))
end

function measured(ops::Vector{Operation}, libraries)
    foreach(op -> agree(op, libraries), ops)
    # Each is come back to, as some disturbances outlast the time given to one
    rounds = [map(op -> compared(op, columns(op, libraries)), ops) for _ in 1:ROUNDS]
    [Result(op, [round[index] for round in rounds]) for (index, op) in enumerate(ops)]
end

# The report

function duration(ns::Float64)
    for (unit, scale) in ("ns" => 1, "µs" => 1e3, "ms" => 1e6)
        ns < 999.5scale && return string(rstrip(@sprintf("%#.3g", ns / scale), '.'), ' ', unit)
    end
    @sprintf("%.2f s ", ns / 1e9)
end

shown(written, value) = if isnothing(value) || isempty(value) "–" else written(value) end
middle(values) = sort(values)[(end + 1) ÷ 2]

function show_table(title::String, results::Vector{Result})
    present = filter(column -> any(result -> haskey(result.times, column), results), CONTENDERS)
    println('\n', rpad(title, 30), join(lpad.(present, 10)), " │", lpad("× floor", 9), lpad("× best", 9), lpad("least–most", 12), " │", lpad("Paths B", 9), lpad("Base B", 9))
    println('─'^(31 + 10length(present)), '┼', '─'^31, '┼', '─'^18)
    for (; op, times, floor, best) in results
        println(rpad(op.name, 30), join(lpad(shown(duration, get(times, column, nothing)), 10) for column in present),
                " │", join(lpad(shown(ratios -> @sprintf("%.2f", middle(ratios)), ratios), 9) for ratios in (floor, best)), lpad(shown(ratios -> @sprintf("%.2f–%.2f", extrema(ratios)...), best), 12),
                " │", join(lpad(shown(bytes -> string(round(Int, bytes)), allocated(op, f)), 9) for f in (op.paths, op.base)))
    end
end

function recorded(table::String, (; op, times, best)::Result)
    least, most = if isempty(best) nothing, nothing else extrema(best) end
    [table; op.name; [get(times, column, nothing) for column in CONTENDERS]; least; most; allocated(op, op.paths); allocated(op, op.base)]
end

const CONTENDERS = [first.(COMPILERS); "Paths"; "BufferIO"; "Base"]

const TABLES = ["names" => ("paths as text, each", (libraries, _) -> names(libraries)),
                "files" => ("files and directories", (_, root) -> files(root)),
                "streams" => ("streams, 1 MB", (_, root) -> streams(root)),
                "bulk" => ("64 MB", (_, root) -> bulk(root))]

function (@main)(args)
    chosen = filter(((name, _),) -> isempty(args) || name in args, TABLES)
    issubset(args, first.(TABLES)) || error("The tables are $(join(first.(TABLES), ", ", " and ")), and not $(join(setdiff(args, first.(TABLES)), ", "))")
    libraries = built()
    rows = mapreduce(vcat, chosen) do (name, (title, operations))
        mktempdir() do root
            results = measured(operations(libraries, root), libraries)
            show_table(title, results)
            map(result -> recorded(name, result), results)
        end
    end
    record("native", ["table"; "operation"; CONTENDERS .* " ns"; "least × best"; "most × best"; "Paths bytes"; "Base bytes"], rows)
end
