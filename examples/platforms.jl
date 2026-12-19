"""
Handling a path of another platform.

Base's path functions follow the platform that Julia is running on, so a
Windows path read from a file on Linux is a single opaque component. A path type
for each platform takes it apart wherever it is.
"""
module Platforms

using Paths

const LOGGED = raw"C:\Users\ada\Documents\thesis.tex"

current() = (name = basename(LOGGED), parts = length(splitpath(LOGGED)))
proposed() = (path = WindowsPath(LOGGED); (name = String(basename(path)), parts = length(collect(path))))

demonstrate() = (; platform = Sys.KERNEL, current = current(), proposed = proposed())

end
