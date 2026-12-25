# Compare filesystems served through FUSE: `julia --project=. bench/fuse/run.jl [scale] [repeats]`
#
# The same workloads are run in a temporary directory of the system's own, named in the report by the filesystem
# it is on, as a measure of the workloads themselves, and in an in-memory filesystem mounted by Paths, by `fuser`,
# the Rust library, where `cargo` can build it, and by `memfs_ll`, the example of libfuse's, where its headers are
# installed. Each answers one request at a time and tells the kernel to cache nothing, so what differs is the
# serving of each request.
#
# All are mounted at once, and each workload is run in them one after another, several times over: what a single
# run takes varies by more than the filesystems differ. The report gives the middle of the repeats, and of each
# ratio the range that the repeats put it in.
#
# This needs `/dev/fuse` and `fusermount3`, and is not something to run in a sandbox or under emulation.

using Downloads
using Printf
using REPL: LineEdit, Terminals
using StyledStrings: @styled_str, blend

include("../results.jl")

const HERE = @__DIR__
const JULIA = Base.julia_cmd()

# The `fuser` filesystem, built if it can be, and otherwise as it was last built
function fuser()
    crate = joinpath(HERE, "fuser-memfs")
    binary = joinpath(crate, "target", "release", "fuser-memfs")
    isnothing(Sys.which("cargo")) || success(pipeline(Cmd(`cargo build --release --quiet`; dir = crate); stderr = devnull))
    if isfile(binary) `$binary` end
end

# libfuse's example, fetched as of the libfuse installed and built against it, and otherwise as it was last built
function memfs()
    dir = joinpath(HERE, "memfs_ll")
    source, binary = joinpath(dir, "memfs_ll.cc"), joinpath(dir, "memfs_ll")
    if !isfile(binary) && !isnothing(Sys.which("pkg-config")) && success(`pkg-config --exists fuse3`)
        version, flags = readchomp(`pkg-config --modversion fuse3`), split(readchomp(`pkg-config --cflags --libs fuse3`))
        mkpath(dir)
        Downloads.download("https://raw.githubusercontent.com/libfuse/libfuse/fuse-$version/example/memfs_ll.cc", source)
        success(`c++ -std=c++20 -O2 -include limits.h -o $binary $source $flags`)
    end
    if isfile(binary) `$binary -f -s` end
end

function served(body, server::Cmd)
    mktempdir() do mountpoint
        process = Base.run(`$server $mountpoint`; wait = false)
        try
            timedwait(() -> ismount(mountpoint) || !process_running(process), 60)
            ismount(mountpoint) || error("Nothing was mounted by $server")
            body(mountpoint)
        finally
            ismount(mountpoint) && Base.run(`fusermount3 -u $mountpoint`)
            wait(process)
        end
    end
end

# Call `body` with a directory served by each of `servers`, all at once
function served(body, servers::Vector{Cmd}, dirs::Vector{String} = String[])
    isempty(servers) && return body(dirs)
    served(dir -> served(body, servers[2:end], [dirs; dir]), first(servers))
end

# Blending starts from the terminal's colours, which the REPL asks it for and a script has to itself. A terminal
# that does not say is waited on for a moment, and blending is then from what colours are usual.
function adoptcolours()
    stdin isa Base.TTY && stdout isa Base.TTY || return
    terminal, properties = Terminals.TTYTerminal(get(ENV, "TERM", "dumb"), stdin, stdout, stderr), LineEdit.TerminalProperties()
    LineEdit.query_colors(properties, terminal)
    replies = @async while properties.awaiting_colors
        readuntil(stdin, "\e]")
        LineEdit.receive_osc!(properties, stdin)
    end
    timedwait(() -> istaskdone(replies), 0.5)
    Terminals.raw!(terminal, false)
end

# The report: each row's rates are coloured by where they lie among the mounts', and each ratio by how Paths fares

shown(value::Float64, digits::Int) = Printf.format(Printf.Format("%.$(digits)f"), value)

# How far `value` lies from `low` to `high`, as ratios go
along(value::Float64, low::Float64, high::Float64) = if low == high 1.0 else clamp(log(value / low) / log(high / low), 0, 1) end

function cell(colour, value::Float64, digits::Int, width::Int)
    isnan(value) && return styled"{shadow:$(lpad('-', width))}"
    styled"{(fg=$(colour(value))):$(lpad(shown(value, digits), width))}"
end

# Grey at one, red by a half and green by double. Falling behind shows quickly, and being ahead in proportion.
function fared(ratio::Float64)
    lean, grey = clamp(log2(ratio), -1, 1), blend(:foreground, :background, 0.5)
    lean >= 0 && return blend(grey, :green, lean)
    strength = sqrt(-lean)
    if strength < 0.5 blend(grey, :yellow, 2strength) else blend(:yellow, :red, 2strength - 1) end
end

# The least and greatest that a ratio was made, each coloured as a ratio is
function spread(low::Float64, high::Float64)
    isnan(low) && return ' '^(RATIO - 10)
    styled" {shadow:(}{(fg=$(fared(low)),weight=light):$(shown(low, 2))}{shadow,light:–}{(fg=$(fared(high)),weight=light):$(shown(high, 2))}{shadow:)}"
end

# The middle of `values`, as they are ordered
middle(values::Vector{Float64}) = (sorted = sort(values); (sorted[(end + 1) ÷ 2] + sorted[end ÷ 2 + 1]) / 2)

# The table, a space in from the edge: a column for the workload, one of `RATE` for each target, and one of `RATIO`
# for each that Paths is set against, of which a ratio and its range take up all but the first `GAP`

const NAME, RATE, RATIO, GAP = 28, 10, 22, 6

centred(text::AbstractString, width::Int) = lpad(rpad(text, (width + textwidth(text)) ÷ 2), width)

ruled(line::Char, targets::Vector{String}) = println(' ', styled"{shadow:$(line^(NAME + RATE * length(targets) + RATIO * (length(targets) - 2)))}")

function heading(targets::Vector{String})
    others = targets[2:end - 1]
    rates, ratios = RATE * length(targets) - 3, RATIO * length(others) - GAP
    ruled('━', targets)
    println(' '^(NAME + 4), styled"{bold:$(centred(\"operations each second\", rates))}", ' '^GAP, styled"{bold:$(centred(\"Paths relative to\", ratios))}")
    println(' '^(NAME + 4), styled"{shadow:$('─'^rates)}", ' '^GAP, styled"{shadow:$('─'^ratios)}")
    println(' ', styled"{bold:$(rpad(\"workload\", NAME))}", join(lpad(target, RATE) for target in targets),
            join(' '^GAP * centred(other, RATIO - GAP) for other in others))
    ruled('─', targets)
end

# What a workload's repeats, `taken` in each target, come to: each target's rate, and of each that Paths is set against
# the middle, least and greatest of the ratios. A repeat runs the targets one after another, so its ratio is of like
# with like: how those spread is what the ratio is good for.
function summed(operations::Int, taken::Vector{Vector{Float64}})
    ratios = [other ./ last(taken) for other in taken[2:end - 1]]
    [operations / middle(times) for times in taken], [(middle(ratio), minimum(ratio), maximum(ratio)) for ratio in ratios]
end

function row(name::String, rates::Vector{Float64}, ratios::Vector{NTuple{3, Float64}})
    low, high = extrema(filter(!isnan, rates[2:end]))
    println(' ', rpad(name, NAME), cell(Returns(:shadow), rates[1], 0, RATE),
            join(cell(rate -> blend(:magenta, :blue, along(rate, low, high)), rate, 0, RATE) for rate in rates[2:end]),
            join(styled"{bold:$(cell(fared, mid, 2, 10))}" * spread(least, most) for (mid, least, most) in ratios))
end

# The mean that suits rates and ratios, of those of `values` that there are
function geomean(values)
    kept = filter(!isnan, collect(Float64, values))
    exp(sum(log, kept) / length(kept))
end

# An updating line, where there is a terminal to update it on
progress(line...) = stdout isa Base.TTY && print("\r\e[2K", line...)

"""
    measure(report, dirs, scale, repeats) -> failures

Run the workloads in each of `dirs`, calling `report` with each one's name,
operations, and what its repeats took in each directory as it ends. What is
returned is each directory's number and what could not be done there.
"""
function measure(report, dirs::Vector{String}, scale::String, repeats::Int)
    failures = IOBuffer()
    open(pipeline(`$JULIA -t4 $(joinpath(HERE, "workloads.jl")) $scale $repeats $dirs`; stderr = failures)) do io
        progress(' ', styled"{shadow:warming up}")
        names, operations = split(readline(io), '\t'), split(readline(io), '\t')
        for (name, count) in zip(names, operations)
            taken = [Float64[] for _ in dirs]
            for run in 1:length(dirs) * repeats
                progress(' ', styled"{bold:$name} {blue:$run}/{blue:$(length(dirs) * repeats)}")
                target, seconds = split(readline(io), '\t')
                push!(taken[parse(Int, target)], parse(Float64, seconds))
            end
            progress()
            report(String(name), parse(Int, count), taken)
        end
    end
    unique(split(line, '\t') for line in eachline(seekstart(failures)))
end

scale, repeats = get(ARGS, 1, "1"), parse(Int, get(ARGS, 2, "5"))
servers = ["memfs_ll" => memfs(), "fuser" => fuser(), "Paths" => `$JULIA --project=$(dirname(dirname(HERE))) $(joinpath(HERE, "serve.jl"))`]
filter!(server -> !isnothing(last(server)), servers)
recording() && length(servers) < 3 && error("memfs_ll and fuser are both needed to record results, and one could not be built")
targets = [String(readchomp(`stat --file-system --format=%T $(tempdir())`)); first.(servers)]

adoptcolours()
heading(targets)
rows, names = Tuple{Vector{Float64}, Vector{NTuple{3, Float64}}}[], String[]
failures = mktempdir() do native
    served(Cmd[last(server) for server in servers]) do dirs
        measure([native; dirs], scale, repeats) do name, operations, taken
            push!(names, name)
            push!(rows, summed(operations, taken))
            row(name, last(rows)...)
        end
    end
end
ruled('─', targets)
row("geometric mean", [geomean(rates[target] for (rates, _) in rows) for target in eachindex(targets)],
    [ntuple(part -> geomean(ratios[other][part] for (_, ratios) in rows), 3) for other in 1:length(targets) - 2])
ruled('━', targets)
foreach(((target, failure),) -> println(' ', styled"{shadow:$(targets[parse(Int, target)]) could not $failure}"), failures)
others = targets[2:end - 1]
record("fuse", ["workload"; [["no mount"]; targets[2:end]] .* " op/s"; vec([kind * other for kind in ("Paths × ", "least × ", "most × "), other in others])],
       [[name; rates; reduce(vcat, collect.(ratios))] for (name, (rates, ratios)) in zip(names, rows)])
