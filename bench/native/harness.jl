# What the benchmarks share: building the native versions, and calling them as the Julia ones are called

using Libdl

include("../results.jl")

const BUILD = mkpath(joinpath(@__DIR__, "build"))
const COMPILERS = ["floor" => out -> `cc -O3 -march=native -shared -fPIC -w -o $out floor.c`,
                   "C" => out -> `cc -O3 -march=native -shared -fPIC -w -o $out native.c`,
                   "Rust" => out -> `rustc --edition 2021 -C opt-level=3 -C target-cpu=native -C panic=abort --crate-type cdylib -o $out native.rs`,
                   "Zig" => out -> `zig build-lib -dynamic -O ReleaseFast -mcpu native -lc --cache-dir $(joinpath(BUILD, "zig")) -femit-bin=$out native.zig`]

# The library of each language that has a compiler here to build it
function built()
    libraries = Pair{String, Ptr{Cvoid}}[]
    for (language, command) in COMPILERS
        library = joinpath(BUILD, "lib$(lowercase(language)).so")
        log = IOBuffer()
        made = !isnothing(Sys.which(first(command(library).exec))) &&
            success(pipeline(Cmd(command(library); dir = @__DIR__); stdout = log, stderr = log))
        if made
            push!(libraries, language => dlopen(library))
        else
            reason = "$language could not be built. $(join(Iterators.take(eachline(seekstart(log)), 3), ' '))"
            recording() && error(reason)
            println(stderr, "Leaving out a column: ", reason)
        end
    end
    libraries
end

"""
    Operation(name, symbol, paths, base; bufferio, p, q, data, before, after, per)

One row of a table: the function `symbol` of each native library, called with
`p`, `q` and `data`, and the same done by `paths`, by `base`, and with streams of
BufferIO by `bufferio`. Each returns a number, on which all must agree.

An operation with something to do `before` or `after` each call, such as to make
what it uses up or to clear away what it made, is timed one call at a time. A
call does the operation `per` times.
"""
struct Operation
    name::String
    symbol::Symbol
    paths::Union{Function, Nothing}
    bufferio::Union{Function, Nothing}
    base::Union{Function, Nothing}
    p::String
    q::String
    data::Vector
    n::Int
    before::Function
    after::Function
    per::Int
end

Operation(name, symbol, paths, base = nothing; bufferio = nothing, p = "", q = "", data = UInt8[], n = length(data), before = Returns(nothing), after = Returns(nothing), per = 1) =
    Operation(name, symbol, paths, bufferio, base, p, q, data, n, before, after, per)

isonce(op::Operation) = !(op.before isa Returns && op.after isa Returns)

struct Native{T}
    f::Ptr{Cvoid}
    p::String
    q::String
    data::Vector{T}
    n::Int
end

(native::Native)() = ccall(native.f, Clong, (Cstring, Cstring, Ptr{Cvoid}, Clong), native.p, native.q, native.data, native.n) % Int

# Each column that has the operation, with the function to call for it
function columns(op::Operation, libraries)
    found = Pair{String, Any}[]
    for (language, library) in libraries
        f = dlsym(library, op.symbol; throw_error = false)
        isnothing(f) || push!(found, language => Native(f, op.p, op.q, op.data, op.n))
    end
    isnothing(op.paths) || push!(found, "Paths" => op.paths)
    isnothing(op.bufferio) || push!(found, "BufferIO" => op.bufferio)
    isnothing(op.base) || push!(found, "Base" => op.base)
    found
end

# Do `op` once in every column. A column with a different answer does other work, or calls the wrong function.
function agree(op::Operation, libraries)
    answers = map(columns(op, libraries)) do (column, f)
        op.before()
        answer = f()
        op.after()
        column => answer
    end
    allequal(last, answers) || error("Not every column does the same for \"$(op.name)\": $(join(answers, ", "))")
end
