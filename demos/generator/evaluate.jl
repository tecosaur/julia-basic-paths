# Running the tour: each chapter in a module of its own, a statement at a time

struct Statement
    source::String
    output::String
    failed::Bool
end

struct Ran
    block::Block
    statements::Vector{Statement}
end

struct Measurement
    seconds::Float64
    allocations::Int
    bytes::Int
end

struct Compared
    label::Union{Nothing, String}
    alike::Bool
    columns::Vector{Pair{Block, Union{Vector{Statement}, Measurement}}}
end

struct DemoError <: Exception
    source::String
    reason::String
end

Base.showerror(io::IO, err::DemoError) = print(io, "DemoError: ", err.reason, " In:\n\n", err.source)

"""
    evaluate(items, scratch::String; budget::Float64) -> Vector

Run the code among `items` in a new module of `Paths`, so that it is code of a
package as a reader's would be, with every public name of `Paths` brought in as
Base's are, and in which `scratch(name)` makes an empty directory under the
directory `scratch`. Shown blocks become `Ran`,
comparisons become `Compared` (measured for `budget` seconds a side when
labelled), hidden blocks are dropped, and the rest is passed through.
"""
function evaluate(items::Vector{Any}, scratch::String; budget::Float64)
    mod = redirect_stderr(() -> Core.eval(Paths, :(module Tour end)), devnull) # which says that it replaces the last
    Core.eval(mod, :(using Paths))
    foreach(name -> Core.eval(mod, :(using Paths: $name)), names(Paths))
    Core.eval(mod, :(scratch(name::String) = (rm(joinpath($scratch, name); force = true, recursive = true); mkpath(joinpath($scratch, name)))))
    out = Any[]
    for item in items
        if item isa Block
            statements = Base.invokelatest(run, mod, item) # in a world that has what earlier blocks defined
            item.kind == :show && push!(out, Ran(item, statements))
        elseif item isa Comparison
            results = if isnothing(item.label)
                map(block -> Base.invokelatest(run, mod, block), item.columns)
            else
                Base.invokelatest(measured, mod, item.columns, budget)
            end
            push!(out, Compared(item.label, item.alike, map(Pair, item.columns, results)))
        else
            push!(out, item)
        end
    end
    out
end

# Each statement of `block` with the text it is written as, a comment before or after it included
function written(block::Block)
    found, pos = Tuple{Any, String}[], 1
    while !isnothing(findnext(r"^\s*[^\s#]"m, block.source, pos))
        expr, next = parsed(block.source, pos)
        next += ncodeunits(match(r"[ \t]*(#[^\n]*)?", block.source, next).match)
        push!(found, (expr, strip(block.source[pos:prevind(block.source, next)])))
        pos = next
    end
    found
end

function run(mod::Module, block::Block)
    statements, threw = Statement[], false
    for (expr, text) in written(block)
        value, printed, err = captured(() -> Core.eval(mod, expr))
        err isa LoadError && (err = err.error) # as an error in expanding a macro arrives
        output = if !isnothing(err)
            block.throws || throw(DemoError(text, "A statement threw $(sprint(showerror, err)), in a block not marked `throws`."))
            threw = true
            printed * "ERROR: " * first(split(sprint(showerror, err), "\n\n"))
        elseif isnothing(value[]) || endswith(text, ';') || Base.is_function_def(expr)
            printed
        else
            printed * Base.invokelatest(shown, mod, value)
        end
        push!(statements, Statement(text, rstrip(output), !isnothing(err)))
    end
    block.throws && !threw && throw(DemoError(block.source, "The block is marked `throws`, but nothing in it threw."))
    statements
end

# As the REPL would show it
shown(mod::Module, value::Ref{Any}) =
    (io = IOBuffer(); show(IOContext(io, :limit => true, :displaysize => (16, 88), :module => mod), MIME"text/plain"(), value[]); String(take!(io)))

# `Meta.parse` does not follow the syntax of the running version (it does not know `typegroup`)
parsed(source::String, pos::Int) = Base.JuliaSyntax.parsestmt(Expr, source, pos; version = VERSION, filename = "tour")

# What `f` gave, printed and threw. The value is kept in a `Ref`: in 1.14.0-beta2 a path within a layer over the
# local filesystem cannot be an element of a tuple or an array, nor one of the arguments splatted into a call
function captured(f)
    value, thrown = Ref{Any}(nothing), Ref{Any}(nothing)
    printed = mktemp() do path, io
        try
            value[] = redirect_stdout(f, io)
        catch err
            thrown[] = err
        end
        flush(io)
        read(path, String)
    end
    value, printed, thrown[]
end

# The block as a function of the module's variables it uses, so that none is a global when it is timed, and those variables
function prepared(mod::Module, block::Block)
    body = Any[]
    for expr in expressions(block)
        expanded = macroexpand(mod, expr) # a variable may be named only within a macro's argument, as in `p"$dir/name"`
        append!(body, if Meta.isexpr(expanded, :toplevel) expanded.args else [expanded] end) # `a; b` is two statements
    end
    variables = filter(name -> isdefined(mod, name) && !isconst(mod, name), collect(symbols!(Set{Symbol}(), body)))
    f = Core.eval(mod, Expr(:->, Expr(:tuple, variables...), Expr(:block, body...)))
    f, map(name -> getglobal(mod, name), Tuple(variables))
end

# What each of `blocks` costs, for `budget` seconds a block
function measured(mod::Module, blocks::Vector{Block}, budget::Float64)
    runs, before, sources = map(block -> prepared(mod, block), blocks), descriptors(), join((block.source for block in blocks), "\n\n")
    measurements = try
        Base.invokelatest(measure, runs, budget)
    catch err
        throw(DemoError(sources, "A measured block threw $(sprint(showerror, err))."))
    end
    left = descriptors() - before
    left > 2 && throw(DemoError(sources, "A measured block left $left files or handles open. It is run many thousands of times: close what it opens."))
    measurements
end

# How many descriptors the process holds, where the system says
descriptors() = if isdir("/proc/self/fd") length(readdir("/proc/self/fd")) else 0 end

expressions(block::Block) = map(first, written(block))

"""
    codesize(block::Block) -> (lines, nodes)

How much code `block` is as it is written: its lines that are neither blank nor
comments, and the nodes of its syntax tree, with each macro call as written and
not as it expands. A path literal counts as the string it is written like: one
node, or one for each part of it and one over when values are interpolated. A
name written with what it belongs to, as `Base.rename` is, counts as one,
and the type that a name is annotated with is not counted.
"""
codesize(block::Block) =
    count(line -> !isempty(line) && !startswith(line, '#'), map(strip, eachsplit(block.source, '\n'))), sum(nodes, expressions(block); init = 0)

function nodes(expr::Expr)
    Meta.isexpr(expr, :(::)) && return if length(expr.args) == 2 nodes(first(expr.args)) else 1 end
    Meta.isexpr(expr, :., 2) && last(expr.args) isa QuoteNode && nodes(first(expr.args)) == 1 && return 1
    Meta.isexpr(expr, :macrocall) && endswith(string(first(expr.args)), "_str") || return 1 + sum(nodes, expr.args; init = 0)
    first(expr.args) == Symbol("@p_str") || return 1
    parts = count(!=(""), Paths.tokens(expr.args[3]))
    if parts == 1 1 else 1 + parts end
end
nodes(::LineNumberNode) = 0
nodes(_) = 1

symbols!(found::Set{Symbol}, name::Symbol) = push!(found, name)
symbols!(found::Set{Symbol}, expr::Expr) = (foreach(arg -> symbols!(found, arg), expr.args); found)
symbols!(found::Set{Symbol}, exprs::Vector) = (foreach(arg -> symbols!(found, arg), exprs); found)
symbols!(found::Set{Symbol}, _) = found

"""
    measure(runs, budget::Float64) -> Vector{Measurement}

The median time of each `f(args...)` of `runs`, over samples taken for `budget`
seconds each (and no fewer than five), each of enough calls to last some tens of
microseconds, with what one call allocates. They take turns, a sample at a time
and in a new order each time, so that whatever else the machine does falls on
all of them.
"""
function measure(runs::Vector, budget::Float64)
    held = map(((f, args),) -> (f(args...); (f, Ref(args))), runs) # compiled before anything is timed
    calls = map(((f, args),) -> max(1, floor(Int, 3e-5 / max(elapsed(f, args, 1), 1e-9))), held)
    samples, start = map(_ -> Float64[], runs), time()
    while length(first(samples)) < 5 || (time() - start < budget * length(runs) && length(first(samples)) < 10_000)
        for index in shuffle(eachindex(held))
            push!(samples[index], elapsed(held[index]..., calls[index]))
        end
    end
    map(((f, args), taken) -> allocated(f, args, median(taken)), runs, samples)
end

allocated(f::F, args::A, seconds::Float64) where {F, A <: Tuple} = Measurement(seconds, @allocations(f(args...)), @allocated(f(args...)))

# The arguments are read from `held` at each call, so that a call the compiler can see through is still made each time
@noinline function elapsed(f::F, held::Ref{A}, calls::Int) where {F, A <: Tuple}
    start = time_ns()
    for _ in 1:calls
        Base.donotdelete(f(held[]...))
    end
    (time_ns() - start) / 1e9calls
end
