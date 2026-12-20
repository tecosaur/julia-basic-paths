# Run the whole suite to its end, whatever fails, and list every set: `julia --project=. test/everything.jl`

using Test

@testset verbose = true "everything" begin
    include("runtests.jl")
end
