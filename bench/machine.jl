# Record what the benchmarks were run with, and on, beside their results

using Dates, TOML

include("results.jl")

version(command) = String(first(eachsplit(readchomp(command), '\n')))

open(joinpath(ENV["BENCH_RESULTS"], "machine.toml"), "w") do io
    TOML.print(io, Dict(
        "date" => today(),
        "processor" => String(strip(first(Sys.cpu_info()).model)),
        "kernel" => version(`uname -sr`),
        "source" => source_hash(),
        "versions" => Dict(
            "julia" => string(VERSION),
            "cc" => version(`cc --version`),
            "rustc" => version(`rustc --version`),
            "zig" => version(`zig version`),
            "go" => version(`go version`),
            "libfuse" => version(`fusermount3 --version`))); sorted = true)
end
