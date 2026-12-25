# What the first use of an operation costs: `julia --project=bench/native bench/native/startup.jl`
#
# Each is done once in a new process, for which the least of several is given. A package takes time to load that Base
# does not, so that has a row to itself. This is for finding what to precompile, and is not among the results recorded.

using Printf

const TIMES = 7

const OPERATIONS = ["read a file" => ("read(P, String)", "read(T, String)"),
                    "write a file" => ("write(joinpath(D, PosixPath(\"out\")), \"text\")", "write(joinpath(S, \"out\"), \"text\")"),
                    "list a directory" => ("readdir(D)", "readdir(S)"),
                    "stat" => ("isfile(P)", "isfile(T)"),
                    "join, and take apart" => ("string(basename(parent(joinpath(D, PosixPath(\"a/b\")))))", "basename(dirname(joinpath(S, \"a\", \"b\")))"),
                    "copy, and remove" => ("rm(cp(P, joinpath(D, PosixPath(\"copy\"))))", "rm(cp(T, joinpath(S, \"copy\")))"),
                    "walk a tree" => ("mapreducepath(Returns(1), +, D)", "sum(length(last(found)) for found in walkdir(S))"),
                    "take a handle, stat it" => ("handle(filesize, P)", "open(filesize, T)")]

# Milliseconds that `code` takes in a new process, after `setup`
function first_use((setup, code))
    script = "$setup; began = time_ns(); $code; print((time_ns() - began) / 1e6)"
    parse(Float64, read(`$(Base.julia_cmd()) --startup-file=no --project=$(@__DIR__) -e $script`, String))
end

# The least of each, which take turns
least(scripts...) = reduce((a, b) -> min.(a, b), (map(first_use, scripts) for _ in 1:TIMES))

function (@main)(_)
    mktempdir() do root
        text = joinpath(root, "file")
        write(text, "text")
        strings = "const T, S = $(repr(text)), $(repr(root))"
        paths = "using Paths; const P, D = parse(Paths.LocalFilepath, $(repr(text))), parse(Paths.LocalFilepath, $(repr(root)))"
        println(rpad("first use, ms", 28), lpad("Paths", 8), lpad("Base", 8))
        println('─'^44)
        for (name, (ours, theirs)) in OPERATIONS
            @printf("%-28s%8.2f%8.2f\n", name, least(paths => ours, strings => theirs)...)
        end
        @printf("%-28s%8.2f\n", "load the package", only(least("" => "using Paths")))
    end
end
