# Paths, a Tour

A tour of typed paths, file handles and filesystem values in Julia

Julia represents filesystem paths as strings. A string can hold any text, so
path functions cannot tell a path from a name, part of a URL or user input, and
mistakes in handling paths are not caught. This page demonstrates a design with
three parts: a path type, *handles* that refer to an open file or directory,
and filesystems as values that can be substituted for one another.

The design has five goals:

- **Easy to use**: ease of use takes priority over ease of implementation.
- **Hard to get wrong**: the easiest code to write is also the correct code.
- **Principled**: behaviour follows from clear definitions, not special cases.
- **Flexible and generic**: new kinds of path, handle and filesystem work with
  existing code unmodified.
- **Comprehensive**: other filesystems work as well as the local one, and can
  replace it.

{standard} Each goal is easy to meet on its own. Meeting all five together is
harder. Where two of them conflict, a "Design" note explains the choice that
was made.

{full} The full reasoning, the alternatives that were considered, and a survey
of how other languages and systems handle paths are in
[Charting a Path for Julia](https://public.tecosaur.net/JuliaPaths.html).

Each section covers one topic. Where there is a comparison to make, the same
task is shown twice: with {base} Base (Julia as it is today) and with {paths} Paths.
All of the example outputs here, and the timings beside them, are generated (in
CI) on each build. The comparisons with other languages in the last chapter are
recorded beforehand, on one machine. Some examples use directories and small helpers that they do not define,
such as `work` or `vault`. These are prepared for the page. The code uses the
public names of Paths without a prefix, as if they were part of Base. Each
section is marked with what it compares ({correctness} correctness,
{ergonomics} ergonomics or {performance} performance).

{standard} Some sections have an "In practice" note that links to real bug
reports caused by the problem the section describes. Each report is numbered,
like this: {bug}

The first chapter shows problems with string paths. The rest build on each
other: pure paths, then files, then handles, then filesystems, then how to
write a filesystem, and last what it all costs. Read them in order if the
design is new to you, or use the contents to go to a topic.

{standard} Most users need only `p"..."` and `Path`. Handles are for code that
uses a file more than once, and the filesystem interface is for packages that
add a filesystem.
