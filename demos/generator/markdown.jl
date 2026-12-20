# The tour as Markdown, with what the page shows at one level of detail

# The items of a chapter that are shown at `level`: a section that is not hides all that is in it
function shownat(items, level::Int)
    out, hidden = Any[], false
    for (shown, item) in detailed(items)
        visible = string(level) in split(shown)
        item isa Heading && item.level == 2 && (hidden = !visible)
        visible && !hidden && push!(out, item)
    end
    out
end

# Each `{bug}` as its number, which is the one it has on the page, whatever the level
numbered(text::AbstractString, reports::Ref{Int}) = replace(text, "{bug}" => _ -> "**[$(reports[] += 1)]**")
numbered(item::Prose, reports::Ref{Int}) = Prose(numbered(item.text, reports))
numbered(item, ::Ref{Int}) = item

# A note, which is a quotation beneath its title
function quotation(note::AbstractString)
    heading, lines... = split(note, '\n')
    join(["> **$(match(r"\"(.*)\"", heading)[1])**"; ">"; map(line -> rstrip("> " * chopprefix(line, "    ")), lines)], '\n')
end

# Prose without the paragraphs that are for a fuller level than `level`, the marks that the page draws as icons and colours,
# and the links to sections that are not among those `linked`
function plain(text::AbstractString, level::Int, linked)
    paragraphs = filter(split(text, r"\n[ \t]*\n")) do paragraph
        mark = match(r"^\s*\{(standard|full)\} ", paragraph)
        isnothing(mark) || findfirst(==(mark[1]), LEVELS) <= level
    end
    replace(join(paragraphs, "\n\n"),
            r"\{(standard|full|base|paths|correctness|ergonomics|performance)\}\s*" => "") |>
        text -> replace(text, r"^!!! .*(?:\n+    .*)+"m => quotation) |>
        text -> replace(text, r"\[([^\]]*)\]\(#([^)]*)\)" => link -> (m = match(r"\[(.*)\]\(#(.*)\)"s, link); if m[2] in linked link else m[1] end))
end

fenced(io::IO, language::String, text::AbstractString) = println(io, "```", language, '\n', text, "\n```\n")

function code(block::Block, statements::Vector{Statement})
    defines(block) && return "julia", block.source
    lines = String[]
    for (; source, output) in statements
        comments, entry = parted(source)
        append!(lines, comments)
        push!(lines, "julia> " * join(entry, "\n       "))
        isempty(output) || push!(lines, output)
    end
    "julia-repl", join(lines, '\n')
end

spent(result::Measurement) =
    string(duration(result.seconds), ", ", result.allocations, if result.allocations == 1 " allocation" else " allocations" end, ", ", memory(result.bytes))

written(io::IO, item::Heading) = println(io, "#"^(item.level + 1), " ", item.title, '\n', if isempty(item.tags) "" else "\n*$(join(item.tags, ", "))*\n" end)
written(io::IO, item::Ran) = fenced(io, code(item.block, item.statements)...)

function written(io::IO, item::Compared)
    isnothing(item.label) || println(io, "**", item.label, "**\n")
    standing = standings(item.columns)
    for (block, result) in item.columns
        println(io, SIDES[block.kind], ":\n")
        if result isa Measurement
            stood = last(standing[block.kind])
            fenced(io, "julia", block.source)
            println(io, spent(result), if isnothing(stood) "" else " ($(first(stood)))" end, '\n')
        else
            fenced(io, code(block, result)...)
        end
    end
end

function table(io::IO, headings, rows)
    foreach(cells -> println(io, "| ", join(cells, " | "), " |"), (headings, map(_ -> "---", headings), rows...))
    println(io)
end

# The figures that a summary draws. Those of the table of every figure are all in the other two
function summary(io::IO, part::Symbol, compared, linked)
    named(row) = if row.id in linked "[$(row.label)](#$(row.id))" else row.label end
    if part == :times
        timed = filter(row -> last(row.base) isa Measurement, compared)
        table(io, ("Comparison", "Base", "Paths", "Paths is"),
              map(row -> (named(row), spent(last(row.base)), spent(last(row.paths)), first(verdict(last(row.base).seconds, last(row.paths).seconds))), timed))
    elseif part == :sizes
        table(io, ("Comparison", "Base lines", "Paths lines", "Base nodes", "Paths nodes"),
              map(row -> (named(row), Iterators.flatten(zip(codesize(first(row.base)), codesize(first(row.paths))))...), compared))
    end
end

written(io::IO, item::Recorded) = written(io, RECORDED[item.part]())
written(io::IO, note::String) = println(io, '*', note, "*\n")
written(io::IO, shown::Table) = table(io, shown.headings, shown.rows)

# A chart as a table of the figures that its dots are at
function written(io::IO, chart::Chart)
    told(points, who) = something((point.figure for point in points if point.who == who)..., "–")
    titled(panel, name) = if isempty(panel.title) name else "$(panel.title): $name" end
    table(io, ["", (titled(panel, name) for panel in chart.panels for (; name) in chart.contenders)...],
          [[row.label; [told(points, who) for points in row.points for (; who) in chart.contenders]] for (_, rows) in chart.groups for row in rows])
    println(io, chart.caption, '\n')
end

"""
    markdown(io::IO, chapters, level::Int, preface::AbstractString, commit::AbstractString, note::AbstractString)

Write to `io` as Markdown what the page of the same `chapters`, `preface`,
`commit` and `note` shows at the `level` of detail, an index of `LEVELS`.
"""
function markdown(io::IO, chapters, level::Int, preface::AbstractString, commit::AbstractString, note::AbstractString)
    title, subtitle, introduction = split(chopprefix(preface, "# "), r"\n\n+"; limit = 3)
    reports = Ref(0)
    shown = map(items -> shownat(map(item -> numbered(item, reports), items), level), chapters)
    linked = Set(item.id for items in shown for item in items if item isa Heading)
    println(io, "# ", title, "\n\n*", replace(subtitle, '\n' => ' '), "*\n\n", plain(numbered(introduction, Ref(0)), level, linked))
    println(io, "\n", note, " Built on ", today(), " from `", commit, "`, at the ", LEVELS[level], " level of detail.\n")
    for items in shown, item in items
        item isa Heading && println(io, "  "^(item.level - 1), "- [", item.title, "](#", item.id, ")")
    end
    println(io)
    for items in shown, item in items
        if item isa Prose
            println(io, plain(item.text, level, linked), '\n')
        elseif item isa Summary
            summary(io, item.part, comparisons(chapters), linked)
        else
            written(io, item)
        end
    end
end
