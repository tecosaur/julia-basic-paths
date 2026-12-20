# The form the tour is written in: Julia files that run as they are, in which
#
#     # text       is prose, in Markdown, and `# # Title` or `# ## Title` a heading
#     ## text      is a comment within the code
#     #: word ...  says how the code that follows is to be treated
#
# The words are `show` (the default: run, and shown with what each statement
# gives, or as it is written where it only defines things), `hide` (run, not shown), `base` and `paths` (the two sides of a
# comparison, when one follows the other), each of which may be followed by
# `throws` where an error is what is being shown; `measure Label`, which has the
# comparison after it timed instead; `about tag ...`, which says what the section
# just headed compares; `summary`, where every measurement is drawn together; and
# `recorded`, where something that the benchmarks in `bench/` recorded is.
#
# The page is read at one of three levels of detail, and `brief`, `short`, `standard`,
# `full` or `all` says at which of them what comes next is shown: at the briefest alone
# (a summary that the fuller prose replaces), at all but the fullest (an outline that
# the fullest fills in), from the standard level up, at the fullest alone, or at every one. Unmarked, headings and comparisons that are not
# timed are shown at every level, and everything else from the standard level up.

struct Heading
    level::Int
    title::String
    id::String
    tags::Vector{String}
end

struct Prose
    text::String
end

struct Block
    kind::Symbol
    throws::Bool
    source::String
end

struct Comparison
    label::Union{Nothing, String}
    alike::Bool # whether its sides do one task, so that how much code each is can be set against the other
    columns::Vector{Block}
end

# One of the drawings of every measurement together: `:times`, `:sizes` or `:table`
struct Summary
    part::Symbol
end

# Something of what the benchmarks recorded, by its name in `RECORDED`
struct Recorded
    part::Symbol
end

# The levels at which the item after it is shown
struct Detail
    levels::String
end

const LEVELS = ("brief", "standard", "full")

const DETAILS = Dict("brief" => "1", "short" => "1 2", "standard" => "2 3", "full" => "3", "all" => "1 2 3")

const KINDS = (:show, :hide, :base, :paths)

slug(title::AbstractString) = strip(replace(lowercase(title), r"[^a-z0-9]+" => "-"), '-')

function literate(text::AbstractString)
    items, prose, code = Any[], String[], String[]
    kind, throws = :show, false
    function settle()
        if !isempty(prose)
            push!(items, Prose(join(prose, '\n')))
            empty!(prose)
        end
        source = strip(join(code, '\n'), '\n')
        empty!(code)
        isempty(strip(source)) && return
        block = Block(kind, throws, source)
        if kind ∉ (:base, :paths)
            push!(items, block)
        elseif !isempty(items) && last(items) isa Comparison && all(column -> column.kind != kind, last(items).columns)
            push!(last(items).columns, block)
        else
            push!(items, Comparison(nothing, true, [block]))
        end
    end
    for line in eachline(IOBuffer(text))
        if startswith(line, "#:")
            settle()
            word, rest = (split(strip(chopprefix(line, "#:")), ' '; limit = 2)..., "")
            if Symbol(word) in KINDS
                kind, throws = Symbol(word), rest == "throws"
            elseif word == "measure"
                push!(items, Comparison(String(rest), true, Block[]))
            elseif word == "unlike"
                push!(items, Comparison(nothing, false, Block[]))
            elseif word == "about"
                heading = last(items)::Heading # `about` comes straight after its heading
                items[end] = Heading(heading.level, heading.title, heading.id, split(rest))
            elseif word == "summary"
                push!(items, Summary(Symbol(rest)))
            elseif word == "recorded"
                push!(items, Recorded(Symbol(rest)))
            elseif haskey(DETAILS, word)
                push!(items, Detail(DETAILS[word]))
            else
                throw(ArgumentError("Unknown directive `$line`. The directives are show, hide, base, paths, measure, unlike, about, summary, recorded, brief, short, standard, full and all."))
            end
        elseif line == "#" || startswith(line, "# ")
            if !isempty(code)
                settle()
                kind, throws = :show, false
            end
            content = chopprefix(chopprefix(line, "#"), " ")
            level = something(findfirst(!=('#'), content), 1) - 1
            if level in 1:2 && startswith(content, "#"^level * " ")
                settle()
                title = strip(content[level+2:end])
                push!(items, Heading(level, title, slug(title), String[]))
            else
                push!(prose, content)
            end
        elseif isempty(strip(line)) && isempty(code)
            settle()
        else
            isempty(prose) || settle()
            push!(code, replace(line, r"^(\s*)## " => s"\1# "))
        end
    end
    settle()
    items
end
