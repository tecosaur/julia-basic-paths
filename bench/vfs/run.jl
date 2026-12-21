# Compare Paths with the filesystem libraries of other languages: `julia --project=. bench/vfs/run.jl`
#
# The same operations are timed on the same kinds of filesystem in each: in memory, on the local disk, confined
# to a directory, read-only, and copy-on-write. `afero/` holds the same in Go with afero, and `rust-vfs/` in Rust
# with the `vfs` crate; each is built and run from here where its toolchain is installed.
# Each time is the least that one call took, over batches timed for about a third of a second.

using Printf
using Paths
using Paths: MemoryFilesystem, JailedFilesystem, ReadOnlyFilesystem, CopyOnWriteFilesystem, LocalFilepath

# The least time one call of `f` takes, in nanoseconds, over batches timed for about a third of a second
function measure(f::F) where {F}
    f()
    batch = 1
    while true
        start = time_ns()
        for _ in 1:batch f() end
        time_ns() - start > 200_000 && break
        batch *= 2
    end
    best, deadline = Inf, time_ns() + 300_000_000
    while time_ns() < deadline
        start = time_ns()
        for _ in 1:batch f() end
        best = min(best, (time_ns() - start) / batch)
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

const SINK = Ref(0)
const TIMES = Pair{Tuple{String, String}, Float64}[]
bytes(entry::Path) = if isfile(entry) filesize(entry) else 0 end

function suite(label::String, root::Path, writable::Bool)
    data = zeros(UInt8, 1024)
    file, missing, wide, tree = p"$root/a/b/c/file", p"$root/a/b/c/missing", p"$root/wide", p"$root/tree"
    out, new = p"$root/a/b/c/out", p"$root/a/b/c/new"
    report(name, f) = push!(TIMES, (label, name) => measure(f))
    report("stat a file", () -> SINK[] += filesize(stat(file)))
    report("stat a missing file", () -> ispath(stat(missing)) && error("found"))
    report("read a 1 KiB file", () -> SINK[] += length(read(file)))
    report("list 200 names, sorted", () -> SINK[] += length(readdir(wide)))
    report("walk 1000 files, sum sizes", () -> SINK[] += mapreducepath(_ -> 0, bytes, +, tree))
    writable || return
    report("write a 1 KiB file", () -> write(out, data))
    report("make and remove a directory", () -> (mkdir(new); rm(new)))
end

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

# Another library's side, which prints a line for each time: the filesystem, the operation, and nanoseconds, with tabs between
function other(dir::String, build::Cmd, binary::String)
    isnothing(Sys.which(first(build.exec))) && return
    success(pipeline(Cmd(build; dir); stdout = devnull, stderr = devnull)) || return
    Dict(map(eachline(Cmd(`$(joinpath(dir, binary))`; dir))) do line
        label, name, time = split(line, '\t')
        (String(label), String(name)) => parse(Float64, time)
    end)
end

duration(ns::Float64) = if ns < 1e3 @sprintf("%.0f ns", ns) elseif ns < 1e6 @sprintf("%.2f µs", ns / 1e3) else @sprintf("%.2f ms", ns / 1e6) end

others = filter(!isnothing ∘ last, [
    "afero" => other(joinpath(@__DIR__, "afero"), `go build -o aferobench .`, "aferobench"),
    "rust-vfs" => other(joinpath(@__DIR__, "rust-vfs"), `cargo build --release --quiet`, joinpath("target", "release", "rustvfsbench"))])

# Each other library's time is followed by how many times Paths' it is: above one, Paths is faster
@printf("%-26s %-28s %10s", "filesystem", "operation", "Paths")
foreach(((name, _),) -> @printf(" %19s", name), others)
println()
for ((label, name), ours) in TIMES
    @printf("%-26s %-28s %10s", label, name, duration(ours))
    for (_, theirs) in others
        time = get(theirs, (label, name), nothing)
        if isnothing(time) @printf(" %19s", "") else @printf(" %10s %7.2f×", duration(time), time / ours) end
    end
    println()
end
