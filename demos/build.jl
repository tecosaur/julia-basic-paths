# Build the tour: `julia --project=. demos/build.jl [directory]`, which writes `index.html` there (`site` by default)

using Paths

include("generator/Generator.jl")

println(Generator.build(joinpath(@__DIR__, "tour"), get(ARGS, 1, joinpath(@__DIR__, "..", "site"))))
