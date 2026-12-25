# Benchmark against other languages, and the kernel

Times the operations of Paths beside the same ones written in C, Rust and Zig, with strings in Base, and as bare system
calls.

```
julia --project=bench/native -e 'using Pkg; Pkg.instantiate()'
taskset -c 4 julia --project=bench/native bench/native/run.jl [names] [files] [streams] [bulk]
```

This takes about a minute for all four tables, or name those wanted. `taskset` keeps it on one core, which matters
most where some are slower than others: pick a fast one. Three more scripts measure what one time for each call does
not show:

```
julia --project=bench/native bench/native/calls.jl
julia --threads=6 --project=bench/native bench/native/threads.jl
julia --project=bench/native bench/native/startup.jl
```

Linux only. `cc`, `rustc` and `zig` (0.15) build the native versions into `build/`, and a language that cannot be built is
left out. `calls.jl` needs `strace`.

## What the columns are

- **floor**: the system calls that do the work in the least time, made with no library. This is the kernel's share of the
  time, which nothing in a language can reduce. Paths as text need no system calls, and so have no floor.
- **BufferIO**, for streams: a path read or written with `Paths.reader` or `Paths.writer`, where **Paths** is an `IOStream`
  from `open`. The ratios are of this column where there is one.
- **C**, **Rust**, **Zig**: the operation as it would plainly be written with the standard library. C has none for
  paths, so there it is written by hand, for text of known length: a second kind of floor.
- **× floor**, **× best**: how many times as long Paths takes as the floor, and as the best of the three languages. This
  is the middle of five rounds, and **least–most** is what the rounds put the second between.
- **Paths B**, **Base B**: the bytes that a call allocates.

## How it is timed

- **Samples:** calls are made in batches of about 30 µs, long enough for the clock to measure and short enough that
  many are not interrupted. The time given is the least. That leaves out garbage collection, whose cost is instead in
  the bytes.
- **Turns:** the columns take turns, in a new order for every sample, so that whatever else the machine does falls on
  all of them. Each operation is come back to in five rounds.
- **Order:** paths as text are of irregular shapes, and are gone over in a new order for every sample. In the same
  order each time the processor learns how every branch goes, and hashing, for one, takes a third as long. The text
  that the streams read is irregular too.
- **Results:** each result is used, and no call is inlined into the loop that times it.

Each function returns a number that says what it did, such as a length or a count. All the columns are checked to give
the same one before any is timed, so none can do less than the others unnoticed.

## Where the work differs

- **Text:** every language uses the same strings of Julia's, where they are in memory, except that a path in Rust owns its
  text and so is a copy.
- **Parsing:** Rust and Zig only copy the text. Paths and C check that it is tidy and make it so.
- **Equality and starting with:** Rust compares segment by segment, as its paths are not kept tidy.
- **Making 1000 files:** the floor and Zig name each file from an open directory, and the others by its whole path.
- **Making directories:** the floor knows that they are missing, and the others have to find out.
- **`realpath`:** the floor knows whether there is a link in the path and how deep it is, and so which way is quickest. C,
  Rust and Base ask of each part whether it is a link, so they take longer the deeper a path is. Zig and Paths do not.
- **Streams:** where the others work in the buffer, so does BufferIO. `IOStream`, which both the Paths and the Base
  columns use, can only make a string for each line.

## What is not measured here

- The speed of a disk, and of a cold cache: files are wherever the system's temporary directory is, which should be in memory.
- Filesystems other than the local one, for which see [`../vfs`](../vfs) and [`../fuse`](../fuse).
- Windows and macOS.

| File | |
|---|---|
| `run.jl` | Times each operation, and prints the tables |
| `calls.jl` | Counts the system calls that each operation makes |
| `threads.jl` | Does the same operation on more and more threads |
| `startup.jl` | Times the first use of an operation in a new process |
| `operations.jl` | What is measured, in Paths and in Base |
| `harness.jl` | Builds and calls the native versions |
| `floor.c`, `native.c`, `native.rs`, `native.zig` | The same operations in the others |
