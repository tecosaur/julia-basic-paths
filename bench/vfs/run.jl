# Compare Paths with the filesystem libraries of other languages: `julia --project=. bench/vfs/run.jl`
#
# The same operations are timed on the same kinds of filesystem in each: in memory, on the local disk, confined
# to a directory, read-only, and copy-on-write. `afero/` holds the same in Go with afero, and `rust-vfs/` in Rust
# with the `vfs` crate; each is built and run from here where its toolchain is installed.
# Each time is the least that one call took. The libraries take turns over several rounds, so that what slows the
# machine for a while is not all in one of them.

using Printf, Random
using Paths
using Paths: MemoryFilesystem, JailedFilesystem, ReadOnlyFilesystem, CopyOnWriteFilesystem, LocalFilepath

include("../results.jl")

const ROUNDS, PERIOD = 5, 60_000_000

# The least time one call of `f` takes, in nanoseconds, over batches of about 30 µs
function measure(f::F) where {F}
    batch, best = 1, Inf
    sample(f, 1)
    while sample(f, batch) * batch < 30_000 batch *= 2 end
    deadline = time_ns() + PERIOD
    while time_ns() < deadline best = min(best, sample(f, batch)) end
    best
end

function sample(f::F, times::Int) where {F}
    start = time_ns()
    for _ in 1:times Base.donotdelete(@noinline f()) end
    (time_ns() - start) / times
end

# As above, for one of `paths`, all of which `f` is called with in a new order each time: the processor would learn how
# each branch goes for one path, or for many in the same order
function measure(f::F, paths::Vector) where {F}
    pass() = foreach(path -> Base.donotdelete(@noinline f(path)), paths)
    pass()
    best, deadline = Inf, time_ns() + PERIOD
    while time_ns() < deadline
        shuffle!(paths)
        best = min(best, sample(pass, 1) / length(paths))
    end
    best
end

function populate(root::Path)
    data = zeros(UInt8, 1024)
    mkpath(p"$root/a/b/c")
    write(p"$root/a/b/c/file", data)
    mkpath(p"$root/wide")
    for i in 0:199
        write(p"$root/wide/file$(string(i))", data[1:16])
    end
    for d in 0:9
        mkpath(p"$root/tree/dir$(string(d))")
        for i in 0:99
            write(p"$root/tree/dir$(string(d))/file$(string(i))", data[1:64])
        end
    end
end

const TIMES = Dict{String, Dict{Tuple{String, String}, Float64}}() # of each library, by filesystem and operation
const ROWS = Tuple{String, String}[]

function keep(library::String, row::Tuple{String, String}, time::Float64)
    times = get!(valtype(TIMES), TIMES, library)
    times[row] = min(get(times, row, Inf), time)
end

bytes(entry::Path) = if isfile(entry) filesize(entry) else 0 end

function suite(label::String, root::Path, writable::Bool)
    data = zeros(UInt8, 1024)
    each(name) = [p"$root/tree/dir$(string(d))/$name$(string(i))" for d in 0:9 for i in 0:99]
    file, missing, wide, tree = p"$root/a/b/c/file", each("gone"), p"$root/wide", p"$root/tree"
    out, new = p"$root/a/b/c/out", p"$root/a/b/c/new"
    function report(name, f, paths...)
        (label, name) in ROWS || push!(ROWS, (label, name))
        keep("Paths", (label, name), measure(f, paths...))
    end
    report("stat a file", path -> filesize(stat(path)), each("file"))
    report("stat a missing file", path -> ispath(stat(path)) && error("found"), missing)
    report("read a 1 KiB file", () -> length(read(file)))
    report("list 200 names, sorted", () -> length(readdir(wide)))
    report("walk 1000 files, sum sizes", () -> mapreducepath(_ -> 0, bytes, +, tree))
    writable || return
    report("write a 1 KiB file", () -> write(out, data))
    report("make and remove a directory", () -> (mkdir(new); rm(new)))
end

function suites()
    memory = MemoryFilesystem()
    populate(root(memory))
    suite("memory", root(memory), true)
    mktempdir() do dir
        dir = LocalFilepath(dir)
        populate(dir)
        suite("local", dir, true)
        jail = JailedFilesystem(dir)
        suite("jail over local", root(jail), true)
        close(jail)
    end
    suite("read-only over memory", root(ReadOnlyFilesystem(memory)), false)
    base = MemoryFilesystem()
    populate(root(base))
    suite("copy-on-write over memory", root(CopyOnWriteFilesystem(base, MemoryFilesystem())), true)
end

# The program of another library, if it can be built
function built(dir::String, build::Cmd, binary::String)
    isnothing(Sys.which(first(build.exec))) && return
    success(pipeline(Cmd(build; dir); stdout = devnull, stderr = devnull)) || return
    Cmd(`$(joinpath(dir, binary))`; dir)
end

duration(ns::Float64) = if ns < 1e3 @sprintf("%.0f ns", ns) elseif ns < 1e6 @sprintf("%.2f µs", ns / 1e3) else @sprintf("%.2f ms", ns / 1e6) end

others = filter(!isnothing ∘ last, [
    "afero" => built(joinpath(@__DIR__, "afero"), `go build -o aferobench .`, "aferobench"),
    "rust-vfs" => built(joinpath(@__DIR__, "rust-vfs"), `cargo build --release --quiet`, joinpath("target", "release", "rustvfsbench"))])
recording() && length(others) < 2 && error("afero and rust-vfs are both needed to record results, and one could not be built")

for _ in 1:ROUNDS
    suites()
    # Each prints a line for each time: the filesystem, the operation, and nanoseconds, with tabs between
    for (library, program) in others, line in eachline(program)
        label, name, time = split(line, '\t')
        keep(library, (String(label), String(name)), parse(Float64, time))
    end
end

# Each other library's time is followed by how many times Paths' it is: above one, Paths is faster
@printf("%-26s %-28s %10s", "filesystem", "operation", "Paths")
foreach(((name, _),) -> @printf(" %19s", name), others)
println()
for (label, name) in ROWS
    ours = TIMES["Paths"][label, name]
    @printf("%-26s %-28s %10s", label, name, duration(ours))
    for (library, _) in others
        time = get(TIMES[library], (label, name), nothing)
        if isnothing(time) @printf(" %19s", "") else @printf(" %10s %7.2f×", duration(time), time / ours) end
    end
    println()
end
record("vfs", ["filesystem"; "operation"; "Paths ns"; first.(others) .* " ns"],
       [[label, name, TIMES["Paths"][label, name], (get(TIMES[library], (label, name), nothing) for (library, _) in others)...] for (label, name) in ROWS])
