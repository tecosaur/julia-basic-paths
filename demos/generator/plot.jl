# Comparisons as a plot: a row for each, and in each panel a dot for every contender, on a logarithmic axis

const WIDTH, ROW, HEADING, GAP, MARGIN = 740, 24, 26, 18, 92
const CROWDED = 46 # how near the marks of an axis can be before their labels touch

"One of those compared: the class that colours it, its name, and what the results call it."
struct Contender
    who::Symbol
    name::String
    column::String
end

Contender(who::Symbol, name::String) = Contender(who, name, name)

"Where a contender is on an axis, and how that is written."
struct Point
    who::Symbol
    at::Float64
    figure::String
end

"A row of a plot: its points in each panel, a section to link to, and words to end it with and their class."
struct Row
    label::String
    points::Vector{Vector{Point}}
    link::Union{Nothing, String}
    note::String
    class::String
end

Row(label, points; link = nothing, note = "", class = "") = Row(label, points, link, note, class)

"An axis from `low` to `high`, on which a value is `written`."
struct Panel
    title::String
    low::Float64
    high::Float64
    written::Function
end

function Panel(title::String, values, written::Function)
    low, high = extrema(values)
    room = max(high / low, 1.5)^0.04
    Panel(title, low / room, high * room, written)
end

# As many marks as there is room to label on an axis `width` across
function ticks(panel::Panel, width::Real)
    decades = floor(Int, log10(panel.low)):ceil(Int, log10(panel.high))
    within(marks) = filter(mark -> panel.low <= mark <= panel.high, marks)
    for steps in ((1, 2, 3, 5), (1, 2, 5), (1,))
        marks = within([step * exp10(decade) for decade in decades for step in steps])
        all(>=(CROWDED), diff(log.(marks)) * width / log(panel.high / panel.low)) && return marks
    end
    within(exp10.(first(decades):2:last(decades)))
end

text(io::IO, class, x, y, anchor, content) = isempty(content) ||
    print(io, "<text class=\"$class\" x=\"$x\" y=\"$y\" text-anchor=\"$anchor\">", escaped(content), "</text>")

line(io::IO, class, (x1, x2), (y1, y2)) = print(io, "<line class=\"$class\" x1=\"$x1\" x2=\"$x2\" y1=\"$y1\" y2=\"$y2\"/>")

function legend(io::IO, contenders)
    x = 6.0
    for (; who, name) in contenders
        width = round(6.4 * length(name); digits = 1)
        print(io, "<g data-who=\"$who\" role=\"button\" aria-pressed=\"true\" tabindex=\"0\"><rect class=\"hit\" x=\"$(x - 6)\" width=\"$(width + 24)\" height=\"20\"/><circle class=\"$who\" cx=\"$x\" cy=\"10\" r=\"5\"/>")
        text(io, "tick", x + 9, 14, "start", name)
        print(io, "</g>")
        x += width + 29
    end
end

"""
    plot(io::IO, groups, panels::Vector{Panel}, contenders::Vector{Contender}; noted = "")

Write an SVG of the `groups`, each a name or `""` and its `Row`s, across the
`panels`. The first of `contenders` is drawn on top. `noted` heads the notes.
"""
function plot(io::IO, groups, panels::Vector{Panel}, contenders::Vector{Contender}; noted::String = "")
    rows = reduce(vcat, last.(groups))
    margin = if all(row -> isempty(row.note), rows) 16 else MARGIN end
    labels = max(200, 5.8 * maximum(row -> length(row.label), rows) + 18)
    span = (WIDTH - margin - labels + GAP) / length(panels) - GAP
    top = if all(panel -> isempty(panel.title), panels) 44 else 60 end
    height = top + ROW * length(rows) + HEADING * count(!isempty ∘ first, groups) + 4
    scales = map(enumerate(panels)) do (index, panel)
        value -> round(labels + (index - 1) * (span + GAP) + span * log(value / panel.low) / log(panel.high / panel.low); digits = 1)
    end
    print(io, "<svg class=\"plot\" viewBox=\"0 0 $WIDTH $height\" role=\"img\" aria-label=\"", escaped(join((contender.name for contender in contenders), ", ", " and ")), " compared\">")
    legend(io, contenders)
    text(io, "tick", WIDTH - 4, top - 12, "end", noted)
    for (panel, across) in zip(panels, scales)
        text(io, "heading", across(sqrt(panel.low * panel.high)), 32, "middle", panel.title)
        for mark in ticks(panel, span)
            line(io, if panel.written(mark) == "1×" "grid one" else "grid" end, (across(mark), across(mark)), (top - 6, height - 4))
            text(io, "tick", across(mark), top - 12, "middle", panel.written(mark))
        end
    end
    series, y = Dict(contender.who => IOBuffer() for contender in contenders), top
    names = Dict(contender.who => contender.name for contender in contenders)
    for (name, rows) in groups
        text(io, "heading", 0, y + 17, "start", name)
        isempty(name) || (y += HEADING)
        for row in rows
            draw(io, series, row, zip(row.points, panels, scales), names, labels - 14, y)
            y += ROW
        end
    end
    for (; who) in reverse(contenders)
        print(io, "<g class=\"series $who\" data-who=\"$who\">", String(take!(series[who])), "</g>")
    end
    print(io, "</svg>")
end

# A row at the height `y`, whose dots go to the `series` of each contender, to be drawn over all the rows
function draw(io::IO, series, row::Row, panels, names, right, y)
    middle = y + ROW ÷ 2
    told(point, panel) = string(names[point.who], if isempty(panel.title) "" else ", $(lowercase(panel.title))" end, ": ", point.figure)
    open, close = if isnothing(row.link) "<g", "</g>" else "<a href=\"$(row.link)\"", "</a>" end
    print(io, open, " class=\"row\"><title>", escaped(join([row.label; [told(point, panel) for (points, panel, _) in panels for point in points]], '\n')),
          "</title><rect class=\"hit\" x=\"0\" y=\"$y\" width=\"$WIDTH\" height=\"$ROW\"/>")
    text(io, "label", right, middle + 4, "end", row.label)
    for (points, panel, across) in panels
        line(io, "span", extrema(point -> across(point.at), points), (middle, middle))
        for point in points
            print(series[point.who], open, "><title>", escaped(told(point, panel)), "</title><circle cx=\"$(across(point.at))\" cy=\"$middle\" r=\"5\"/>", close)
        end
    end
    text(io, "note $(row.class)", WIDTH - 4, middle + 4, "end", row.note)
    print(io, close)
end
