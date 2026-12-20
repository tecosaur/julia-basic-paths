# What the page shows of the benchmarks in `bench/`, as `bench/run.sh` recorded them

module Results
    include("../../bench/results.jl")
end

const RESULTS = joinpath(@__DIR__, "..", "..", "bench", "results")

struct Chart
    groups::Vector{Pair{String, Vector{Row}}}
    panels::Vector{Panel}
    contenders::Vector{Contender}
    noted::String
    caption::String
end

struct Table
    headings::Vector{String}
    rows::Vector{Vector{String}}
end

cells(name::String) = map(line -> String.(split(line, '\t')), eachline(joinpath(RESULTS, "$name.tsv")))

# The rows of a table of results, each by the headings of its cells
function results(name::String)
    headings, rows... = cells(name)
    map(row -> Dict(zip(headings, row)), rows)
end

number(row, column::String) = if !isempty(row[column]) parse(Float64, row[column]) end
seconds(row, column::String) = if !isempty(row["$column ns"]) number(row, "$column ns") / 1e9 end

multiple(ratio::Real) = string(if ratio >= 10 round(Int, ratio) elseif isinteger(ratio) Int(ratio) else round(ratio; sigdigits = 3) end, '×')

# `made` of the row of each operation in `groups`
function chosen(made, rows, groups; by::String = "operation")
    found = Dict(row[by] => row for row in rows)
    map(groups) do (name, operations)
        name => map(operations) do operation
            haskey(found, operation) || throw(ArgumentError("The page shows \"$operation\", which is not in the results of the benchmarks. Record them again with `bench/run.sh`."))
            made(operation, found[operation])
        end
    end
end

spread(groups) = [point.at for (_, rows) in groups for row in rows for points in row.points for point in points]

# Paths against other languages

const PATHS, BUFFERED = Contender(:paths, "Paths"), Contender(:bufferio, "Paths with BufferIO", "BufferIO")
const OTHERS = [Contender(:base, "Base"), Contender(:c, "C"), Contender(:rust, "Rust"), Contender(:zig, "Zig")]

const OUTLINE = ["" => ["stat", "open and close", "read 200 B", "copy 200 B, remove", "walk 1000 files", "remove 1000 files"]]
const FILES = ["Looking up" => ["stat", "stat, nothing there", "stat, from an open directory", "open and close", "realpath", "realpath, through a link", "realpath, through a link, deep"],
               "Reading and writing" => ["read 200 B", "read 64 kB", "read, nothing there", "write 200 B"],
               "Changing" => ["rename there and back", "make and remove a directory", "link, read the link, remove", "copy 200 B, remove", "mkpath, three levels", "mkpath, already there"],
               "Many at once" => ["readdir, of 50", "walk 1000 files", "sizes of 1000 files", "make 1000 files", "remove 1000 files"]]
const TEXT = ["Making" => ["parse, already tidy", "parse, with . and ..", "join two segments", "join, by a literal", "replace the extension"],
              "Taking apart" => ["parent", "last name", "go over the segments"],
              "Comparing" => ["equality, of equal paths", "hash", "starts with", "relative, to one above", "relative, to another"]]
const STREAMS = ["" => ["lines, a string for each", "lines, in place", "count the words", "add up a column of a CSV", "keep some lines", "write 20,000 short pieces", "add up bytes, one by one", "8 B from each of 1000 places"]]

function languages(table::String, groups, caption::String, contenders = [PATHS; OTHERS]; relative::Bool = false, noted::Contender = PATHS)
    rows = chosen(filter(row -> row["table"] == table, results("native")), groups) do operation, row
        limit = if relative seconds(row, "floor") else 1.0 end
        points = [Point(who, time / limit, if relative "$(duration(time)), $(multiple(time / limit))" else duration(time) end)
                  for (who, time) in ((who, seconds(row, column)) for (; who, column) in contenders) if !isnothing(time)]
        Row(operation, [points]; note = duration(seconds(row, noted.column)))
    end
    Chart(rows, [Panel("", spread(rows), if relative multiple else duration end)], contenders, "$(noted.column) takes", caption)
end

const LIMIT = "1× is the system calls that do the work in the least time, made directly. Further left is faster."

# Paths against what serves the same purpose elsewhere: how many times as long as Paths each takes

const LIBRARIES = [PATHS, Contender(:go, "afero, in Go", "afero"), Contender(:rust, "vfs, in Rust", "rust-vfs")]
const FILESYSTEMS = ["memory" => "Memory", "local" => "Local", "jail over local" => "Jail", "copy-on-write over memory" => "Copy-on-write"]

function filesystems()
    found = Dict((row["filesystem"], row["operation"]) => row for row in results("vfs"))
    rows = map(unique(row["operation"] for row in results("vfs"))) do operation
        Row(operation, map(FILESYSTEMS) do (filesystem, _)
            row = found[filesystem, operation]
            [Point(who, seconds(row, column) / seconds(row, "Paths"), duration(seconds(row, column))) for (; who, column) in LIBRARIES]
        end)
    end
    groups = ["" => rows]
    Chart(groups, [Panel(title, spread(groups), multiple) for (_, title) in FILESYSTEMS], LIBRARIES, "",
          "How long each library takes, as a multiple of what Paths takes: to the right of Paths is slower than it, and to the left faster.")
end

const SERVERS = [PATHS, Contender(:cpp, "libfuse's memfs_ll, in C++", "memfs_ll"), Contender(:rust, "fuser, in Rust", "fuser")]
const WORKLOADS = ["Files" => ["create empty files", "write 4 KiB files", "read 4 KiB files", "stat files", "open and close", "rename files", "remove files"],
                   "Directories" => ["list with types", "make a directory tree", "walk a directory tree", "remove a directory tree"],
                   "Within a file" => ["read sequentially, 1 MiB", "read at random, 4 KiB", "write at random, 4 KiB"]]

function mounted()
    rows = chosen(results("fuse"), WORKLOADS; by = "workload") do workload, row
        Row(workload, [[Point(who, if who == :paths 1.0 else number(row, "Paths × $column") end, "$(row["$column op/s"]) a second") for (; who, column) in SERVERS]])
    end
    Chart(rows, [Panel("", spread(rows), multiple)], SERVERS, "", "How long each takes, as a multiple of what Paths takes. Each serves files that it holds in memory, one request at a time.")
end

# What is better read as numbers

const COLUMNS = ["floor", "C", "Rust", "Zig", "Paths", "Base"]
const COUNTED = ["" => ["stat", "read 64 kB", "make and remove a directory", "copy 200 B, remove", "realpath", "mkpath, already there", "walk 1000 files", "remove 1000 files"]]

shown(written, value) = if isnothing(value) "–" else written(value) end

function counts()
    thousands(count) = replace(string(Int(count)), r"(?<=\d)(?=(\d{3})+$)" => ",")
    rows = chosen((operation, row) -> [operation; [shown(thousands, number(row, column)) for column in COLUMNS]], results("calls"), COUNTED)
    Table(["System calls"; "Directly"; COLUMNS[2:end]], last(only(rows)))
end

function threads()
    headings, rows... = cells("threads")
    Table(["Millions a second"; ""; chopprefix.(headings[3:end], "M/s ")], map(row -> replace(row, "floor" => "directly"), rows))
end

function everything()
    Table(["Operation"; "Directly"; COLUMNS[2:end]; "With BufferIO"; "Paths allocates"; "Base allocates"],
          map(results("native")) do row
              [row["operation"]; [shown(duration, seconds(row, column)) for column in [COLUMNS; "BufferIO"]]; [shown(memory, number(row, "$side bytes")) for side in ("Paths", "Base")]]
          end)
end

# What the benchmarks were run on, and whether that was with the source as it is
function machine()
    recorded = TOML.parsefile(joinpath(RESULTS, "machine.toml"))
    release(tool) = match(r"\d+\.\d+(\.\d+)?", recorded["versions"][tool]).match
    string("Recorded on ", Dates.format(recorded["date"], "d U yyyy"), " with Julia ", recorded["versions"]["julia"], ", on ", recorded["kernel"], " with ",
           replace(recorded["processor"], r"\((R|TM)\)" => ""), ", against C with GCC ", release("cc"), ", Rust ", release("rustc"), ", Zig ", release("zig"), " and Go ", release("go"),
           ". Files were in memory.", if recorded["source"] == Results.source_hash() "" else " The source of the package has changed since." end)
end

# What `#: recorded` can ask for
const RECORDED = (outline = () -> languages("files", OUTLINE, LIMIT; relative = true),
                  files = () -> languages("files", FILES, LIMIT * " Point at a dot or a name to pick it out, or at a row for its figures. Click a name to hide it."; relative = true),
                  text = () -> languages("names", TEXT, "The time for one path. The C is written by hand for each, as C has no library for paths."),
                  streams = () -> languages("streams", STREAMS, "Of about a megabyte. Paths alone and Base both use an `IOStream`.", [PATHS; BUFFERED; OTHERS]; noted = BUFFERED),
                  calls = counts, filesystems = filesystems, mounted = mounted, threads = threads, everything = everything, machine = machine)

draw(io::IO, chart::Chart, shown::AbstractString) = figure(io -> plot(io, chart.groups, chart.panels, chart.contenders; chart.noted), io, chart.caption, shown)
draw(io::IO, note::String, shown::AbstractString) = print(io, "<p class=\"built\"", disclosed(shown), ">", escaped(note), "</p>")

function draw(io::IO, table::Table, shown::AbstractString)
    print(io, "<div class=\"table\"", disclosed(shown), "><table><thead><tr>", map(heading -> "<th>$(escaped(heading))</th>", table.headings)..., "</tr></thead><tbody>")
    foreach(row -> print(io, "<tr><th>", escaped(first(row)), "</th>", map(cell -> "<td>$(escaped(cell))</td>", row[2:end])..., "</tr>"), table.rows)
    print(io, "</tbody></table></div>")
end
