# Mount an in-memory filesystem with Paths until it is unmounted: `julia --project=. bench/fuse/serve.jl <mountpoint>`

using Paths

mount = Paths.FUSE.mount(Paths.root(Paths.MemoryFilesystem()), parse(Paths.LocalFilepath, ARGS[1]))
wait(mount)
