# Whether a handle that nothing else holds outlives the calls made with it, while other threads collect garbage without pause.
# Run on several threads by the tests of the local filesystem, and prints the errors there were

using Paths
using Paths: LocalFilepath, PosixPath, RelativePath, errorcode

const DIR = parse(LocalFilepath, mktempdir())
const FILE = joinpath(DIR, PosixPath("file"))
const NAME = PosixPath("file")
write(FILE, "text")

const OPERATIONS = (
    () -> chmod(handle(FILE), 0o644),
    () -> Paths.utime(handle(FILE), 1, 1),
    () -> isreadable(handle(FILE)) || error("not readable"),
    () -> realpath(handle(FILE)),
    () -> close(open(handle(FILE))),
    () -> close(open(handle(FILE; read = true))),
    () -> read(handle(FILE)) == b"text" || error("other text"),
    () -> ispath(stat(RelativePath(handle(DIR), NAME))) || error("absent"),
    () -> read(RelativePath(handle(DIR), NAME)) == b"text" || error("other text"),
    () -> ispath(stat(first(Paths.children(DIR)))) || error("absent"),
    () -> readdir(handle(DIR)) == ["file"] || error("other names"))

function attempt(operation, seconds)
    found, start = Set{String}(), time()
    while time() - start < seconds
        try
            operation()
        catch err # that descriptors run out is only for want of a collection
            err isa Union{SystemError, Paths.FilesystemError} && errorcode(err) == Libc.EMFILE || push!(found, sprint(showerror, err))
        end
    end
    found
end

foreach(operation -> attempt(operation, 0.01), OPERATIONS)
const DONE = Threads.Atomic{Bool}(false)
collector = Threads.@spawn while !DONE[]
    GC.gc(false)
    resume = time_ns() + 200_000
    while time_ns() < resume
        GC.safepoint()
    end
end
for (index, operation) in enumerate(OPERATIONS), found in fetch.([Threads.@spawn(attempt(operation, 0.5)) for _ in 1:2]), message in found
    println(index, ": ", message)
end
DONE[] = true
wait(collector)
