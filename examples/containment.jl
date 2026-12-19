"""
Whether a path lies within a directory.

The obvious test on strings compares characters, so `/data2` is "within"
`/data`. On paths, a prefix is a prefix of segments.
"""
module Containment

using Paths

current(path, dir) = startswith(path, dir)
proposed(path, dir) = startswith(PosixPath(path), PosixPath(dir))

function demonstrate()
    map(("/data/2024/a.csv", "/data2/secret.csv", "/data")) do path
        (; path, within = "/data", current = current(path, "/data"), proposed = proposed(path, "/data"))
    end
end

end
