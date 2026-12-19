# Run every example, and show what each implementation gave: `julia --project=. examples/run.jl`

using Paths

const EXAMPLES = ("interpolation", "normalisation", "containment", "platforms", "checkthenuse", "exclusive", "workingdirectory",
                  "confinement", "readonly", "testing", "treesize", "listing", "scratch", "ignored", "archives")

results = map(EXAMPLES) do name
    file = joinpath(@__DIR__, name * ".jl")
    name => (readlines(file)[2], invokelatest(example -> example.demonstrate(), include(file))) # each example is defined as it is reached
end

for (name, (summary, result)) in results
    println(name, ": ", summary)
    rows = if result isa NamedTuple; (result,) else result end
    foreach(row -> println("    ", row), rows)
end
