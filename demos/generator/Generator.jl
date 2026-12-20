"""
The tour of the design as a page: `build` runs the chapters of a directory, each
a Julia file in the form that `literate` reads, and writes what they showed and
how long they took as one HTML file, and as Markdown at each level of detail.
"""
module Generator

using Base64, Dates, Markdown, Paths, Random, Statistics, TOML
using JuliaSyntaxHighlighting: highlight
using StyledStrings: annotations

include("literate.jl")
include("evaluate.jl")
include("plot.jl")
include("render.jl")
include("recorded.jl")
include("markdown.jl")

"""
    build(tour::String, site::String; budget::Float64 = 0.5) -> String

Run the chapters in the directory `tour` (its `.jl` files, in the order of their
names, introduced by its `preface.md`) and write the page to `index.html` in
the directory `site`, with the fonts it uses beside it, giving each side of each
measurement `budget` seconds. What the page shows at each level of detail is
written there too, as `brief.md`, `standard.md` and `full.md`.
"""
function build(tour::String, site::String; budget::Float64 = 0.5)
    tour, site, origin = abspath(tour), abspath(site), pwd() # a chapter that shows what `cd` does can leave the process elsewhere
    files = sort!(filter(endswith(".jl"), readdir(tour; join = true)))
    scratch = joinpath(tempdir(), "tour") # a fixed place, as its name is in what the tour shows
    rm(scratch; force = true, recursive = true)
    chapters = try
        map(file -> evaluate(literate(read(file, String)), scratch; budget), files)
    finally
        cd(origin)
        rm(scratch; force = true, recursive = true)
    end
    ids = [item.id for items in chapters for item in items if item isa Heading]
    allunique(ids) || throw(ArgumentError("Two headings of the tour share a name: $(join(unique(filter(id -> count(==(id), ids) > 1, ids)), ", ")). Each is the address of its section."))
    path = joinpath(mkpath(site), "index.html")
    commit = try
        readchomp(pipeline(`git -C $(@__DIR__) rev-parse --short HEAD`; stderr = devnull))
    catch
        "an unrecorded commit"
    end
    note = string("Run with Julia ", VERSION, " on ", Sys.KERNEL, " (", Sys.ARCH, ", ", strip(first(Sys.cpu_info()).model),
                  "). Each time beside code is the median of the runs that fit in a fraction of a second, on that machine. Small differences are within the noise.")
    preface = read(joinpath(tour, "preface.md"), String)
    open(io -> page(io, chapters, preface, commit, note), path; write = true)
    for (level, name) in enumerate(LEVELS)
        open(io -> markdown(io, chapters, level, preface, commit, note), joinpath(site, name * ".md"); write = true)
    end
    fonts = mkpath(joinpath(site, "fonts"))
    foreach(font -> cp(joinpath(@__DIR__, "assets", font), joinpath(fonts, font); force = true), filter(endswith(".woff2"), readdir(joinpath(@__DIR__, "assets"))))
    path
end

end
