# Compare Paths with C, Rust, Zig, Base, and bare system calls: `julia --project=bench/native bench/native/run.jl [table...]`
#
# The tables are `names`, `files`, `streams` and `bulk`, and all of them are made if none is named. The README says
# how to read them.

using Printf, Random

include("harness.jl")
include("operations.jl")

const ROUNDS, SECONDS, SAMPLE = 5, 0.03, 3e-5

# The seconds that a call of `f` takes, over `times` calls. Nothing is learnt from what surrounds a call, or left out
# of it because its result is not used.
function sample(f::F, times::Int) where {F}
    start = time_ns()
    for _ in 1:times Base.donotdelete(@noinline f()) end
    (time_ns() - start) / 1e9 / times
end

# How many calls make a sample long enough for the clock to measure
function calls_for(f)
    sample(f, 1)
    times = 1
    while sample(f, times) * times < SAMPLE / 2 times *= 2 end
    times
end

# The least time in each column of `fs`, which take turns in a new order for every sample, so that whatever else the
# machine does falls on all of them
function compared(op::Operation, fs::Vector)
    times = if isonce(op) fill(1, length(fs)) else map(calls_for, fs) end
    least, taken = fill(Inf, length(fs)), 0
    deadline = time_ns() + SECONDS * length(fs) * 1e9
    while time_ns() < deadline || taken < 3
        for column in shuffle(eachindex(fs))
            op.before()
            least[column] = min(least[column], sample(fs[column], times[column]))
            op.after()
        end
        taken += 1
    end
    least ./ op.per
end

function allocated(f::F, before, after) where {F}
    before()
    bytes = @allocated f()
    after()
    bytes
end

function duration(seconds::Float64)
    for (unit, scale) in ("ns" => 1e9, "µs" => 1e6, "ms" => 1e3)
        value = seconds * scale
        value < 999.5 && return if value < 9.995 @sprintf("%.2f %s", value, unit) elseif value < 99.95 @sprintf("%.1f %s", value, unit) else @sprintf("%.0f %s", value, unit) end
    end
    @sprintf("%.2f s ", seconds)
end

cell(shown, ::Nothing) = "–"
cell(shown, value) = shown(value)

middle(values) = sort(values)[(end + 1) ÷ 2]

function table(title::String, ops::Vector{Operation}, libraries)
    foreach(op -> agree(op, libraries), ops)
    cells = [columns(op, libraries) for op in ops]
    # Each operation is come back to, as some disturbances last for longer than one is measured for
    rounds = [[Dict(zip(first.(cell), compared(op, last.(cell)))) for (op, cell) in zip(ops, cells)] for _ in 1:ROUNDS]
    shown = [first.(libraries); "Paths"; "Base"]
    println('\n', rpad(title, 30), join(lpad.(shown, 10)), " │", lpad("× floor", 9), lpad("× best", 9), lpad("least–most", 12), " │", lpad("Paths B", 9), lpad("Base B", 9))
    println('─'^(31 + 10length(shown)), '┼', '─'^31, '┼', '─'^18)
    for (index, op) in enumerate(ops)
        times = [round[index] for round in rounds]
        time(column) = if haskey(first(times), column) minimum(getindex.(times, column)) end
        # How many times as long as the least of `others` Paths takes, in each round
        function ratios(others)
            there = filter(column -> haskey(first(times), column), others)
            isempty(there) && return
            [round["Paths"] / minimum(column -> round[column], there) for round in times]
        end
        floor, best = ratios(["floor"]), ratios(["C", "Rust", "Zig"])
        bytes(f) = if !isnothing(f) allocated(f, op.before, op.after) / op.per end
        println(rpad(op.name, 30), join(lpad(cell(duration, time(column)), 10) for column in shown),
                " │", join(lpad(cell(x -> @sprintf("%.2f", middle(x)), ratio), 9) for ratio in (floor, best)),
                lpad(cell(x -> @sprintf("%.2f–%.2f", extrema(x)...), best), 12),
                " │", join(lpad(cell(x -> string(round(Int, x)), bytes(f)), 9) for f in (op.paths, op.base)))
    end
end

const TABLES = ["names" => ("paths as text, each", (libraries, _) -> names(libraries)),
                "files" => ("files and directories", (_, root) -> files(root)),
                "streams" => ("streams, 1 MB", (_, root) -> streams(root)),
                "bulk" => ("64 MB", (_, root) -> bulk(root))]

function (@main)(args)
    chosen = filter(((name, _),) -> isempty(args) || name in args, TABLES)
    issubset(args, first.(TABLES)) || error("The tables are $(join(first.(TABLES), ", ", " and ")), and not $(join(setdiff(args, first.(TABLES)), ", "))")
    libraries = built()
    for (_, (title, operations)) in chosen
        mktempdir(root -> table(title, operations(libraries, root), libraries))
    end
end
