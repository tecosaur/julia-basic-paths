# # Costs
#: brief
# This chapter collects the timed comparisons of the tour, and sets Paths beside
# other languages.

#
# Replacing strings with a path type could add overhead. This chapter collects
# every measurement from the tour, and sets Paths beside other languages and
# libraries. At the full level of detail it also covers streams, threads,
# compilation, how much code each side takes, and the memory that a path and a
# handle use.

# ## Timings
#: about performance
#: brief
# Each row is a comparison from the tour and links back to its section.

#
# Each row is a comparison from an earlier section and links back to it.

#: summary times

#: standard
# The differences have three causes.
#
# - Where both sides make the same system calls (reading a file, listing a
#   directory, checking that a file exists), the time is dominated by the
#   system call. A path adds no overhead, and is slightly faster where Base
#   allocates a `StatStruct` to answer a yes-or-no question.
# - Where a path already stores what the string functions have to find on each
#   call (where its root ends, where its last segment begins, the type of a
#   directory entry), that work is not repeated.
# - Where the filesystem is different (memory instead of a temporary directory,
#   an archive read without extracting it), the Base side does work that the
#   Paths side does not need.
#
# Paths is slower by design in one row: taking a handle for a single
# operation adds an `open` that a path does not need.

#: full
# These timings repeat one input, as it is written on the page, so a processor
# learns the way through it. Operations on paths as text can take twice as long
# on paths not just seen. The comparisons below use a thousand paths, in a new
# order each time.

# ## Against the system
#: about performance
#: brief
# An operation on files cannot take less time than the system calls it needs.
# Most in Paths take within a quarter of that, as the best of C, Rust and Zig do.

#: brief
#: recorded outline

#
# An operation on files cannot take less time than the system calls it needs. The
# plot shows how many times as long each takes as those calls made directly,
# beside the same operation written in C, Rust and Zig with their standard
# libraries, and with strings in Base.

#: recorded files

#
# Three operations stand out. Reading a file that is not there costs an exception, in
# Paths as in Base, where the others return an error. `realpath` first asks the
# kernel whether a path has a link in it, which is quicker when it has none and
# slower when it does. C, Rust and Base ask about each part of the path in turn,
# which takes longer the deeper it is. `mkpath` first looks whether there is
# anything to make.

#
# Part of the difference from Base is in the number of system calls.

#: recorded calls

#: recorded machine

#: standard
# ## Paths as text
#: about performance
#
# Taking a path apart needs no system calls. Paths checks and tidies a path when
# it is made, which Rust and Zig do not, and so has less to do afterwards.

#: recorded text

#: full
# ## Streams
#: about performance
#
# Streams are not part of this design: `open` of a path gives an `IOStream`, as
# `open` of a string does. A path can also be read and written with
# [BufferIO](https://github.com/BioJulia/BufferIO.jl), which shows what another
# kind of stream could do. It can work on text in place, as the other languages
# do here, where an `IOStream` makes a string of each line.

#: recorded streams

#: standard
# ## Against other libraries
#: about performance
#
# Four kinds of filesystem, beside the libraries that programs in Go and Rust use
# for the same.

#: recorded filesystems

#
# Paths is behind at finding a single file in memory. It goes there by way of each
# directory, which may be a link, where the other two look up the whole path at
# once. It is further behind in copy-on-write, where it looks for each part of a
# path in both layers, so that a link in one can lead to a file in the other.

#: full
# A filesystem can also be mounted, for other programs to use. This is
# `MemoryFilesystem` beside two others written for the purpose.

#: full
#: recorded mounted

#: full
# ## Threads
#: about performance
#
# Whether threads get in each other's way. Each does the same operation on a file
# of its own.

#: recorded threads

#: full
# ## Every benchmark
#: about performance

#: recorded everything

#: full
# ## How much code
#: about ergonomics
#
# This section counts the code on each side of a comparison, in lines and in
# syntax tree nodes. Only comparisons in which both sides do the same task are
# included. Lines are counted as shown, without blank lines or comments. In the
# node count, a path literal is one node, like a string. A qualified name such
# as `Base.rename` is one node, and type annotations are not counted. Setup
# shared by both sides is not counted.
#
# The two sides come to about the same amount of code. Most pairs are equal in
# both counts.

#: summary sizes

#: summary table

#: full
# ## Memory
#: about performance
#
# A pure path is its text and two positions in it, which is two words. A path
# in the local filesystem is the same size, because the local filesystem has no
# data to store. A local handle is a file descriptor and some flags.

#: show
sizeof(PosixPath), sizeof(typeof(p"/usr/lib"))
sizeof(typeof(handle(p"/usr")))

# A path in another filesystem also contains that filesystem, so its size
# depends on what the filesystem stores.

sizeof(typeof(root(MemoryFilesystem())))

#: full
#: full
# ## Compilation
#: about performance
#
# All filesystems share one path type, parameterised by the filesystem. Code
# written for `Path` is therefore compiled once for each filesystem it is used
# with, as for any parametric type. Most of the logic is in the pure path
# operations, which are compiled once for each pure path type and shared: every
# `FilePath` over a `PosixPath` uses the same code for parsing, joining and
# splitting, whatever its filesystem.
