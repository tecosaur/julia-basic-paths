# FUSE benchmark

Runs one set of workloads against four directories:

- **tmpfs**, or whichever filesystem the system's temporary directory is on: no mount of ours, which measures the
  workloads themselves;
- **memfs_ll**: the in-memory example of [libfuse](https://github.com/libfuse/libfuse)'s, run single-threaded;
- **fuser**: an in-memory filesystem written with [`fuser`](https://github.com/cberner/fuser), in `fuser-memfs/`,
  which holds what files contain as `MemoryFilesystem` does: in blocks, of which those that a file gives up are
  kept for ones that grow;
- **Paths**: `MemoryFilesystem`, mounted with `Paths.FUSE.mount`.

The mounted filesystems each answer one request at a time, have the kernel cache nothing, and accept writes of up
to 128 KiB, so that what differs between them is how each request is served.

```
julia --project=. bench/fuse/run.jl [scale] [repeats]
```

`scale` multiplies the 2000 files and 128 MiB that the workloads use, and defaults to 1. `repeats`, 5 unless given,
is how many times each workload is run in each target.

What one run takes varies by more than the targets differ, so all are mounted at once and a workload is run in
them one after another, with what it works on made afresh each time, before the next repeat does the same in
another order. A row of the report is printed as its workload ends, giving operations each second from the middle of the repeats. Each ratio of Paths to
another target is the middle of the ratios that the repeats gave, followed by the least and the greatest of them:
a range that spans one says that the two cannot be told apart. A workload that a target does not support, as
`memfs_ll` does not symbolic links, is left blank. The last row is the geometric mean of each column, over the
workloads that the column has a value for.

In a terminal, each row's rates are coloured from magenta for the slowest mount to blue for the fastest, and each
ratio from red at a half or less, through yellow, to grey at one, and on to green at two or more.

It needs `/dev/fuse` and `fusermount3`. `cargo` builds the `fuser` filesystem, and a C++ compiler with libfuse's
headers (`fuse3-devel`, `libfuse3-dev`) builds `memfs_ll`, whose source is fetched into `memfs_ll/` for the
version of libfuse installed. A column is left out where its filesystem cannot be built. Run it on a real machine: under emulation the numbers say little.

| File | |
|---|---|
| `run.jl` | Builds, mounts, runs the workloads on each target, and prints the comparison |
| `workloads.jl` | The workloads, using only Base and strings; can be pointed at any directories |
| `serve.jl` | Mounts the Paths filesystem until it is unmounted |
| `fuser-memfs/` | The `fuser` filesystem |
| `memfs_ll/` | Where libfuse's example is fetched and built; not kept in the repository |
