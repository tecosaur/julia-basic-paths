# The results that `run.sh` records: a table for each benchmark, which it has written to the directory `BENCH_RESULTS`

using SHA

recording() = haskey(ENV, "BENCH_RESULTS")

written(::Nothing) = ""
written(value) = string(value)
function written(value::Float64)
    rounded = round(value; sigdigits = 3)
    if isnan(rounded) "" elseif isinteger(rounded) string(Int(rounded)) else string(rounded) end
end

"""
    record(name, header, rows)

Write `rows` as the table `name`, with tabs between its cells, if results are
being recorded. What was not measured is an empty cell.
"""
function record(name::String, header::Vector{String}, rows)
    recording() || return
    open(joinpath(ENV["BENCH_RESULTS"], "$name.tsv"), "w") do io
        println(io, join(header, '\t'))
        foreach(row -> println(io, join(map(written, row), '\t')), rows)
    end
end

# What tells whether the package has changed since it was measured, committed or not
function source_hash()
    context = SHA256_CTX()
    for part in ("src", "ext"), (dir, _, files) in walkdir(joinpath(dirname(@__DIR__), part)), file in sort(files)
        update!(context, read(joinpath(dir, file)))
    end
    bytes2hex(digest!(context))
end
