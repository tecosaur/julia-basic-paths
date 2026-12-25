#!/bin/sh
# Run every benchmark, and record the results in `bench/results/`: `bench/run.sh`
#
# `JULIA` is the command for Julia, `julia +1.14+opt` unless given. This needs `cc`, `rustc`, `cargo`, `zig`, `go`,
# `strace`, libfuse's headers and leave to mount with FUSE, and stops if any is missing. What was recorded before is
# replaced only once all is done.
set -eu
cd "$(dirname "$0")/.."
julia=${JULIA:-julia +1.14+opt} # unquoted below, as it can be more than one word
BENCH_RESULTS=$(mktemp -d)
export BENCH_RESULTS
trap 'rm -r "$BENCH_RESULTS"' EXIT

# One thread of each core, the fastest first. The very first is left alone, as interrupts often go to it.
cores=$(lscpu --parse=CPU,CORE,MAXMHZ | grep -v '^#' | sort -t, -k3,3nr -k1,1n | awk -F, '!seen[$2]++ { print $1 }' | tail -n +2)
one=$(echo "$cores" | head -n 1)
six=$(echo "$cores" | head -n 6 | paste -sd, -)

$julia --project=bench/native -e 'using Pkg; Pkg.instantiate()'
$julia --project=. bench/machine.jl
taskset -c "$six" $julia --project=. bench/fuse/run.jl
taskset -c "$one" $julia --project=bench/native bench/native/run.jl
taskset -c "$one" $julia --project=. bench/vfs/run.jl
$julia --project=bench/native bench/native/calls.jl
taskset -c "$six" $julia --threads=6 --project=bench/native bench/native/threads.jl

mkdir -p bench/results
cp "$BENCH_RESULTS"/* bench/results/
echo "Recorded in bench/results"
