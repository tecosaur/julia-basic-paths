# Count the system calls that each operation makes: `julia --project=bench/native bench/native/calls.jl`
#
# `strace` watches a second Julia do each operation once, having done it before to compile it. Between one operation
# and the next, that one asks for a file that marks which it is at. Calls for memory are left out, as are those of
# the other threads that Julia has.

using Printf

include("harness.jl")
include("operations.jl")

const MARK = "/benchmark-mark/"
const APART = ("brk", "mmap", "munmap", "madvise", "mprotect", "mremap")

mark(index::Int) = @ccall access("$MARK$index"::Cstring, 0::Cint)::Cint

# The operations with their columns, in an order that both processes know them by
listed(root::String, libraries) = [(op, column, f) for op in files(root) for (column, f) in columns(op, libraries)]

function traced(root::String)
    libraries = built()
    cells = listed(root, libraries)
    foreach(op -> agree(op, libraries), unique(first.(cells)))
    GC.enable(false)
    for (index, (op, _, f)) in enumerate(cells)
        op.before()
        mark(index)
        f()
        mark(0)
        op.after()
    end
end

# The names of the calls made for each mark, from the lines of `strace`: a process, a name, and what it was given
function calls(trace::String)
    made, current, worker = Dict{Int, Vector{String}}(), 0, ""
    for line in eachline(trace)
        found = match(r"^(\d+)\s+(\w+)\(", line)
        isnothing(found) && continue
        at = match(Regex("$MARK(\\d+)"), line)
        if !isnothing(at)
            current, worker = parse(Int, at[1]), found[1]
        elseif current != 0 && found[1] == worker && found[2] ∉ APART
            push!(get!(Vector{String}, made, current), found[2])
        end
    end
    made
end

# `openat fstat 2×close`, with what is repeated given once, where it first is
function summary_of(made::Vector{String})
    join(((times = count(==(name), made); if times == 1 name else "$(times)×$name" end) for name in unique(made)), ' ')
end

function (@main)(args)
    args == ["traced"] && return mktempdir(traced)
    isnothing(Sys.which("strace")) && error("This needs strace")
    libraries = built()
    cells = mktempdir(root -> map(((op, column, _),) -> (op.name, column), listed(root, libraries)))
    made = mktemp() do trace, _
        run(`strace -f -s 128 -o $trace $(Base.julia_cmd()) --threads=1 --project=$(@__DIR__) $(@__FILE__) traced`)
        calls(trace)
    end
    counts = Dict(cell => get(made, index, String[]) for (index, cell) in enumerate(cells))
    shown = [first.(libraries); "Paths"; "Base"]
    println(rpad("system calls", 30), join(lpad.(shown, 7)), "  of Paths")
    println('─'^(32 + 7length(shown) + 40))
    rows = map(unique(first.(cells))) do name
        number(column) = if haskey(counts, (name, column)) length(counts[name, column]) end
        made = summary_of(counts[name, "Paths"])
        println(rpad(name, 30), join(lpad(something(number(column), "–"), 7) for column in shown), "  ", made)
        [name; number.(shown); made]
    end
    record("calls", ["operation"; shown; "calls of Paths"], rows)
end
