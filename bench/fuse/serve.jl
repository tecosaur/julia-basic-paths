# Mount an in-memory filesystem with Paths until it is unmounted: `julia --project=. bench/fuse/serve.jl <mountpoint>`

using Paths

mount = Paths.FUSE.mount(Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/"), ARGS[1])
wait(mount)
