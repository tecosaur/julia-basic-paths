# The page: one self-contained HTML file

const SIDES = Dict(:base => "Base", :paths => "Paths")

# The classes that code is marked with, by the face the highlighter gives it
const FACES = Dict(
    :julia_keyword => "k", :julia_funcall => "f", :julia_funcdef => "f", :julia_macro => "m", :julia_type => "t",
    :julia_string => "s", :julia_string_delim => "s", :julia_char => "s", :julia_char_delim => "s", :julia_cmd => "s",
    :julia_cmd_delim => "s", :julia_regex => "s", :julia_number => "n", :julia_bool => "n", :julia_singleton_identifier => "n",
    :julia_symbol => "n", :julia_comment => "c", :julia_operator => "o", :julia_assignment => "o", :julia_typedec => "o",
    :julia_builtin => "o", :julia_broadcast => "o", :julia_comparator => "o")

asset(name::AbstractString) = read(joinpath(@__DIR__, "assets", name), String)

# What a section compares is marked by an icon, as is each kind of note: Lucide's, each kept under the name of what it marks
const TAGS = ("correctness", "ergonomics", "performance")
const ICONS = (TAGS..., "practice", "design", "bug", "copy", "check", "sun-moon", "menu", "x")

icons() = string("<svg width=\"0\" height=\"0\" style=\"position:absolute\" aria-hidden=\"true\">", map(name -> replace(asset(name * ".svg"), r"<svg[^>]*>"s => "<symbol id=\"$name\" viewBox=\"0 0 24 24\">", "</svg>" => "</symbol>"), ICONS)..., "</svg>")

function icon(tag::AbstractString)
    tag in TAGS || throw(ArgumentError("A section is said to be about `$tag`, which is not one of $(join(TAGS, ", "))."))
    "<svg class=\"icon $tag\" role=\"img\" aria-label=\"$tag\"><title>$tag</title><use href=\"#$tag\"/></svg>"
end

escaped(text::AbstractString) = replace(text, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")

function highlighted(source::AbstractString)
    text, out, at = highlight(source), IOBuffer(), 1
    for (; region, label, value) in sort!(collect(annotations(text)); by = annotation -> first(annotation.region))
        class = get(FACES, value, nothing)
        (label != :face || isnothing(class) || first(region) < at) && continue
        stop = thisind(source, last(region)) # a region ends at the last byte of its last character
        print(out, escaped(source[at:prevind(source, first(region))]), "<span class=\"", class, "\">", escaped(source[first(region):stop]), "</span>")
        at = nextind(source, stop)
    end
    print(out, escaped(source[at:end]))
    String(take!(out))
end

function quantity(value::Real, units)
    scale, unit = units[something(findlast(((scale, _),) -> value >= scale, units), 1)]
    scaled = value / scale
    string(if scaled >= 100 || isinteger(scaled) round(Int, scaled) else round(scaled; sigdigits = 3) end, " ", unit)
end

duration(seconds::Real) = quantity(seconds * 1e9, (1 => "ns", 1e3 => "µs", 1e6 => "ms", 1e9 => "s"))
memory(bytes::Real) = quantity(bytes, (1 => "B", 1024 => "KiB", 1024^2 => "MiB", 1024^3 => "GiB"))

# How the second of two times stands to the first, in words and as a class
function verdict(base::Real, paths::Real)
    ratio = base / paths
    if 1 / 1.05 <= ratio <= 1.05
        "on par", "par"
    elseif ratio > 1
        "$(factor(ratio))× faster", "faster"
    else
        "$(factor(1 / ratio))× slower", "slower"
    end
end

factor(ratio::Real) = if ratio >= 10 round(Int, ratio) elseif ratio >= 2 round(ratio; digits = 1) else round(ratio; digits = 2) end

# The lines of comment that come before the code of a statement, and those of the code
function parted(source::AbstractString)
    lines = split(source, '\n')
    start = findfirst(line -> !startswith(lstrip(line), '#'), lines)
    lines[1:start-1], lines[start:end]
end

# Code as it is entered at the REPL: a prompt before its first line, and the lines after it set in beneath.
# Comments that come before the code are set above the prompt
function entered(source::AbstractString)
    comments, lines = parted(source)
    code = replace(highlighted(join(lines, '\n')), "\n" => "\n<span class=\"prompt\">       </span>")
    string(map(line -> highlighted(line) * "\n", comments)..., "<span class=\"prompt\">julia&gt; </span>", code)
end

# Whether `block` only defines things: it is then set as it is written, and not as it is entered at the REPL
defines(block::Block) =
    all(((expr, _),) -> expr isa Expr && (expr.head in (:struct, :abstract, :macro, :const) || Base.is_function_def(expr)), written(block))

function code(io::IO, block::Block, statements::Vector{Statement})
    defines(block) && return print(io, "<pre class=\"in\">", highlighted(block.source), "</pre>")
    for statement in statements
        print(io, "<pre class=\"in\">", entered(statement.source), "</pre>")
        isempty(statement.output) && continue
        print(io, "<pre class=\"out", if statement.failed " failed" else "" end, "\">", escaped(statement.output), "</pre>")
    end
end

# For each side that was timed: its time as a share of the slower, and for Paths how it stands to Base
function standings(columns)
    times = Dict(block.kind => result.seconds for (block, result) in columns if result isa Measurement)
    stood = if haskey(times, :base) && haskey(times, :paths) verdict(times[:base], times[:paths]) else nothing end
    Dict(kind => (round(100 * seconds / maximum(values(times)); digits = 1), if kind == :paths stood else nothing end) for (kind, seconds) in times)
end

# What one side cost, beneath its code: a bar for its time against the slower side's, the time and what was allocated,
# and at the end of Paths' how it stands
function cost(io::IO, result::Measurement, (share, stood))
    print(io, "<p class=\"cost\"><i class=\"bar\" style=\"width:", share, "%\"></i><b>", duration(result.seconds), "</b> <span>", result.allocations,
          if result.allocations == 1 " allocation" else " allocations" end, "</span> <span>", memory(result.bytes), "</span>")
    isnothing(stood) || print(io, "<span class=\"verdict ", last(stood), "\">", first(stood), "</span>")
    print(io, "</p>")
end

function column(io::IO, block::Block, result, standing)
    print(io, "<figure class=\"side ", block.kind, "\"><figcaption>", SIDES[block.kind], "</figcaption><div class=\"code\"><div class=\"lines\">")
    if result isa Measurement
        foreach(((_, text),) -> print(io, "<pre class=\"in\">", entered(text), "</pre>"), written(block))
        print(io, "</div></div>")
        cost(io, result, standing[block.kind])
    else
        code(io, block, result)
        print(io, "</div></div>")
    end
    print(io, "</figure>")
end

function comparison(io::IO, compared::Compared, shown::AbstractString)
    print(io, "<div class=\"compare", if length(compared.columns) == 1 " alone" else "" end, "\"", disclosed(shown), ">")
    isnothing(compared.label) || print(io, "<p class=\"measured\">", escaped(compared.label), "</p>")
    standing = standings(compared.columns)
    foreach(((block, result),) -> column(io, block, result, standing), compared.columns)
    print(io, "</div>")
end

# Code that prose quotes without running it, set as the code that is run is but for a prompt
quoted(block::AbstractString) =
    string("<div class=\"code\"><div class=\"lines\"><pre class=\"in\">",
           highlighted(rstrip(replace(block, "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&#39;" => "'", "&amp;" => "&"))), "</pre></div></div>")

# Markdown as HTML, with the icon of each note that has one before its title, and a badge in place of each `{bug}`:
# the marks of where a report of something going wrong begins to be told, numbered through the page by `reports`.
# `{correctness}` and its like are the icons that sections are marked with, each kept on a line with the word after it
function prose(text::AbstractString, reports::Ref{Int})
    noted = replace(Markdown.html(Markdown.parse(text)), Regex("<div class=\"admonition ($(join(ICONS, '|')))\"><p class=\"admonition-title\">") =>
        s"<div class=\"admonition \1\"><p class=\"admonition-title\"><svg class=\"icon\" aria-hidden=\"true\"><use href=\"#\1\"/></svg>")
    replace(noted, r"<pre><code class=\"language-julia\">(.*?)</code></pre>"s => block -> quoted(block[35:end-13]),
            "<p>{standard} " => "<p data-levels=\"2 3\">", "<p>{full} " => "<p data-levels=\"3\">",
            r"\{(base|paths)\}\s*(\w+)" => s"<b class=\"\1\">\2</b>", map(tag -> Regex("\\{$tag\\}\\s*(\\w+)") => SubstitutionString("<span class=\"marked\">$(icon(tag))\\1</span>"), TAGS)..., "{bug}" => _ -> string("<span class=\"report\" id=\"report-", reports[] += 1, "\" title=\"Bug report ", reports[], "\">",
                                          "<svg class=\"icon\" aria-hidden=\"true\"><use href=\"#bug\"/></svg>", reports[], "</span>"))
end

# The measured comparisons of a chapter, each with the section it is in
# Every comparison of the tour that has both sides doing one task: what it is called, the section it is in, and for each side its
# block and what running it gave
function comparisons(chapters)
    rows = NamedTuple[]
    for items in chapters
        section = nothing
        for item in items
            item isa Heading && (section = item)
            item isa Compared && item.alike || continue
            sides = Dict(block.kind => (block, result) for (block, result) in item.columns)
            haskey(sides, :base) && haskey(sides, :paths) &&
                push!(rows, (; label = something(item.label, section.title), id = section.id, base = sides[:base], paths = sides[:paths]))
        end
    end
    rows
end

function figure(draw, io::IO, caption::AbstractString, shown::AbstractString)
    print(io, "<figure class=\"summary\"", disclosed(shown), ">")
    draw(io)
    print(io, "<figcaption>", replace(escaped(caption), r"`([^`]*)`" => s"<code>\1</code>"), "</figcaption></figure>")
end

const BOTH = [Contender(:paths, "Paths"), Contender(:base, "Base")]

# A row for a comparison, with each of `values` of its two sides in a panel of its own
compared(row, values, written; note...) =
    Row(row.label, [[Point(who, value(getfield(row, who)), written(value(getfield(row, who)))) for (; who) in BOTH] for value in values]; link = "#" * row.id, note...)

spread(rows::Vector{Row}, panel::Int) = [point.at for row in rows for point in row.points[panel]]

# The time of every comparison that was timed, drawn together
function timeplot(io::IO, rows, shown::AbstractString)
    timed = map(filter(row -> last(row.base) isa Measurement, rows)) do row
        note, class = verdict(last(row.base).seconds, last(row.paths).seconds)
        compared(row, [side -> last(side).seconds], duration; note, class)
    end
    figure(io -> plot(io, ["" => timed], [Panel("", spread(timed, 1), duration)], BOTH; noted = "Paths is"), io,
           "The median time of each measured comparison in the tour, on a logarithmic scale: further left is faster.", shown)
end

# How much code each side is, of every comparison whose sides do one task
function sizeplot(io::IO, rows, shown::AbstractString)
    whole(value) = string(round(Int, value))
    sized = map(row -> compared(row, [side -> Float64(first(codesize(first(side)))), side -> Float64(last(codesize(first(side))))], whole), rows)
    figure(io -> plot(io, ["" => sized], [Panel(title, spread(sized, index), whole) for (index, title) in enumerate(("Lines", "Nodes"))], BOTH), io,
           "The lines and syntax nodes of each side of a comparison, on logarithmic scales: further left is less code.", shown)
end

# Every figure of both plots
function figures(io::IO, rows, shown::AbstractString)
    print(io, "<div class=\"table sides\"", disclosed(shown), "><table><thead><tr><th rowspan=\"2\">Comparison</th><th colspan=\"5\">Base</th><th colspan=\"5\">Paths</th><th rowspan=\"2\">Paths is</th></tr><tr>",
          "<th>lines</th><th>nodes</th><th>time</th><th>allocs</th><th>memory</th>"^2, "</tr></thead><tbody>")
    for (; label, id, base, paths) in rows
        print(io, "<tr><th><a href=\"#", id, "\">", escaped(label), "</a></th>")
        for (block, result) in (base, paths)
            print(io, "<td>", join(codesize(block), "</td><td>"), "</td>")
            if result isa Measurement
                print(io, "<td>", duration(result.seconds), "</td><td>", result.allocations, "</td><td>", memory(result.bytes), "</td>")
            else
                print(io, "<td></td>"^3)
            end
        end
        words, class = if last(base) isa Measurement verdict(last(base).seconds, last(paths).seconds) else "", "" end
        print(io, "<td class=\"", class, "\">", words, "</td></tr>")
    end
    print(io, "</tbody></table></div>")
end

# What `#: summary` can ask for, with the levels each is shown at unless told otherwise
const SUMMARIES = (times = (timeplot, "1 2 3"), sizes = (sizeplot, "2 3"), table = (figures, "3"))

# The levels of detail an item is shown at when nothing says otherwise, and the attribute that says so on the page
levels(::Heading) = "1 2 3"
levels(item::Compared) = if isnothing(item.label) "1 2 3" else "2 3" end
levels(item::Summary) = last(SUMMARIES[item.part])
levels(_) = "2 3"

disclosed(shown::AbstractString) = if shown == "1 2 3" "" else " data-levels=\"$shown\"" end

# Each item with the levels it is shown at: those of the `Detail` before it, or its own
function detailed(items)
    out, given = Pair{String, Any}[], nothing
    for item in items
        if item isa Detail
            given = item.levels
        else
            push!(out, something(given, levels(item)) => item)
            given = nothing
        end
    end
    out
end

function contents(io::IO, chapters)
    print(io, "<ol class=\"chapters\">")
    for (number, items) in enumerate(chapters)
        headings = filter(((_, item),) -> item isa Heading, detailed(items))
        chapter = last(first(headings))
        print(io, "<li><a href=\"#", chapter.id, "\"><span class=\"number\">", number, "</span>", escaped(chapter.title), "</a><ol>")
        for (shown, section) in Iterators.drop(headings, 1)
            print(io, "<li", disclosed(shown), "><a href=\"#", section.id, "\">", escaped(section.title), "</a>")
            foreach(tag -> print(io, icon(tag)), section.tags)
            print(io, "</li>")
        end
        print(io, "</ol></li>")
    end
    print(io, "</ol>")
end

# A timed comparison of one line a side, which can be set out as a row among others like it
terse(item) = item isa Compared && !isnothing(item.label) && length(item.columns) == 2 &&
    all(((block, result),) -> result isa Measurement && !occursin('\n', block.source), item.columns)

# Timed comparisons that follow one another, one to a row beneath one pair of headings: what was timed, then each side
# with its cost
function rows(io::IO, run)
    shown = join(sort!(unique!(reduce(vcat, map(((levels, _),) -> split(levels), run)))), ' ')
    print(io, "<div class=\"timings\"", disclosed(shown), "><p class=\"heads\">", map(side -> "<span class=\"$side\">$(SIDES[side])</span>", (:base, :paths))..., "</p>")
    for (levels, compared) in run
        standing = standings(compared.columns)
        print(io, "<div class=\"timing\"", disclosed(levels), "><p class=\"what\">", escaped(compared.label), "</p>")
        for (block, result) in compared.columns
            print(io, "<div class=\"cell ", block.kind, "\"><pre class=\"in\">", entered(block.source), "</pre>")
            cost(io, result, standing[block.kind])
            print(io, "</div>")
        end
        print(io, "</div>")
    end
    print(io, "</div>")
end

function chapter(io::IO, number::Int, items, measured, reports::Ref{Int})
    section, entries, index = 0, detailed(items), 1
    while index <= length(entries)
        shown, item = entries[index]
        run = index:something(findnext(((_, next),) -> !terse(next), entries, index), length(entries) + 1) - 1
        if length(run) >= 3
            rows(io, entries[run])
            index = last(run) + 1
            continue
        end
        index += 1
        if item isa Heading && item.level == 1
            print(io, "<section class=\"chapter\" id=\"", item.id, "\"><h2><span class=\"number\">", number, "</span>", escaped(item.title), "</h2>")
        elseif item isa Heading
            section > 0 && print(io, "</section>")
            section += 1
            print(io, "<section class=\"demo\" id=\"", item.id, "\"", disclosed(shown), "><h3><span class=\"number\" data-chapter=\"", number, "\"></span><a href=\"#", item.id, "\">",
                  escaped(item.title), "</a>")
            isempty(item.tags) || print(io, "<span class=\"tags\">", map(tag -> icon(tag) * " " * tag, item.tags)..., "</span>")
            print(io, "</h3>")
        elseif item isa Prose
            print(io, "<div class=\"prose\"", disclosed(shown), ">", prose(item.text, reports), "</div>")
        elseif item isa Ran
            print(io, "<div class=\"code\"", disclosed(shown), "><div class=\"lines\">")
            code(io, item.block, item.statements)
            print(io, "</div></div>")
        elseif item isa Compared
            comparison(io, item, shown)
        elseif item isa Summary
            first(SUMMARIES[item.part])(io, measured, shown)
        elseif item isa Recorded
            draw(io, RECORDED[item.part](), shown)
        end
    end
    section > 0 && print(io, "</section>")
    print(io, "</section>")
end

"""
    page(io::IO, chapters, preface::AbstractString, commit::AbstractString, note::AbstractString)

Write the whole page to `io`: the `preface` (Markdown: a heading that is the
title of the page, a paragraph that is its subtitle, and an introduction), the
evaluated `chapters`, the `commit` it was built from to go above the title with
the date, and a `note` on how to go beneath the introduction.
"""
function page(io::IO, chapters, preface::AbstractString, commit::AbstractString, note::AbstractString)
    title, subtitle, introduction = split(chopprefix(preface, "# "), r"\n\n+"; limit = 3)
    rows, reports = comparisons(chapters), Ref(0)
    print(io, "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<title>", escaped(title), "</title>\n",
          "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<meta name=\"color-scheme\" content=\"light dark\">\n",
          "<meta name=\"description\" content=\"", escaped(replace(subtitle, '\n' => ' ')), "\">\n",
          "<link rel=\"icon\" type=\"image/svg+xml\" href=\"data:image/svg+xml;base64,", base64encode(asset("favicon.svg")), "\">\n",
          "<style>\n", asset("page.css"), "</style>\n</head>\n<body>\n", icons(), "<input type=\"checkbox\" id=\"drawer\" aria-label=\"Contents\"><label for=\"drawer\" id=\"burger\" title=\"Contents\">",
          "<svg class=\"icon\" aria-hidden=\"true\"><use href=\"#menu\"/></svg><svg class=\"icon\" aria-hidden=\"true\"><use href=\"#x\"/></svg></label>",
          "<label for=\"drawer\" id=\"shade\"></label><nav id=\"contents\"><div id=\"reading\"><fieldset id=\"detail\"><legend>Level of detail</legend>",
          map(((value, name),) -> "<label><input type=\"radio\" name=\"detail\" id=\"detail-$name\" value=\"$value\"$(if value == 2 " checked" else "" end)>$name</label>",
              enumerate(LEVELS))..., "</fieldset><button id=\"theme\" type=\"button\" title=\"Light or dark\" aria-label=\"Light or dark\" hidden>",
          "<svg class=\"icon\" aria-hidden=\"true\"><use href=\"#sun-moon\"/></svg></button></div><details open><summary>Contents</summary>")
    contents(io, chapters)
    print(io, "</details><p class=\"key\">", map(tag -> "<span>" * icon(tag) * " " * tag * "</span>", TAGS)..., "</p></nav>\n",
          "<main id=\"top\"><header><p class=\"stamp\">", today(), ", from <code>", commit, "</code></p><h1>", escaped(title), "</h1><p class=\"subtitle\">", escaped(replace(subtitle, '\n' => ' ')),
          "</p><div class=\"prose\">", prose(introduction, Ref(0)), "</div><p class=\"built\">", escaped(note), "</p></header>\n")
    foreach(((number, items),) -> chapter(io, number, items, rows, reports), enumerate(chapters))
    print(io, "</main>\n<script>\n", asset("page.js"), "</script>\n</body>\n</html>\n")
end
