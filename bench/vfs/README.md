# Benchmark against other filesystem libraries

Times the same operations in Paths, in [afero](https://github.com/spf13/afero) (Go) and in
[`vfs`](https://github.com/manuel-woelker/rust-vfs) (Rust), on five kinds of filesystem:

| Here | afero | rust-vfs |
|---|---|---|
| `MemoryFilesystem` | `MemMapFs` | `MemoryFS` |
| the local filesystem | `OsFs` | `PhysicalFS` |
| `JailedFilesystem` over the local filesystem | `BasePathFs` over `OsFs` | `AltrootFS` over `PhysicalFS` |
| `ReadOnlyFilesystem` over memory | `ReadOnlyFs` over `MemMapFs` | none |
| `CopyOnWriteFilesystem` over memory | `CopyOnWriteFs` over `MemMapFs` | `OverlayFS` over `MemoryFS` |

```
julia --project=. bench/vfs/run.jl
```

`go` builds the afero side and `cargo` the rust-vfs side, each fetching its library the first time. A column is
left out where its toolchain is missing or the build fails. Each time is the least that one call took. The
libraries take turns over five rounds, so that what slows the machine for a while is not all in one of them. Beside each other library's time is how many times Paths' time it
is: above one, Paths is faster.

The three do not do the same work everywhere:

- afero's `BasePathFs` and rust-vfs's `AltrootFS` put a directory in front of each path, and a symbolic link can
  lead out of it. `JailedFilesystem` resolves each path within its root.
- afero's `CopyOnWriteFs` looks in the layer and then in the base. rust-vfs's `OverlayFS` does the same and
  records removals. `CopyOnWriteFilesystem` also follows symbolic links within the union.
- afero's `MemMapFs` and rust-vfs's `MemoryFS` are each one map from a whole path to a file.
  `MemoryFilesystem` is a tree of directories, with symbolic and hard links.
- afero is given each path as a string. Paths and rust-vfs are given a path made beforehand.
- `stat` is of each of 1000 files, in a new order each time, as a processor learns the way through one that is
  looked up again and again.
- The walk is `afero.Walk`, `walk_dir` and `mapreducepath`.

| File | |
|---|---|
| `run.jl` | Times Paths, builds and runs the other sides, and prints the comparison |
| `afero/main.go` | The same operations with afero |
| `rust-vfs/src/main.rs` | The same operations with rust-vfs |
