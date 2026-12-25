# Benchmarks

| | |
|---|---|
| [`native`](native) | Paths against C, Rust, Zig, Base, and bare system calls |
| [`vfs`](vfs) | other filesystems, against the libraries of Go and Rust |
| [`fuse`](fuse) | filesystems mounted with FUSE, against others in C++ and Rust |

Each can be run by itself, as its README says, and leaves out what cannot be built. To record them all:

```
bench/run.sh
```

This uses `julia +1.14+opt`, or the command in `JULIA`. It takes some minutes, and needs everything that they are
compared with. It writes `results/`, which is checked in: a table for each benchmark, with tabs between its cells, and
in `machine.toml` what they were run on and with, and a hash of the source that was measured. Run it on a real machine
with little else going on.
