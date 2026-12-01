using Test
include(joinpath(@__DIR__, "fixtures", "generator.jl"))
using .Fixtures

@testset "Recension" begin
    include("test_scaffold.jl")
    include("test_generator.jl")
    include("test_prober.jl")
    include("test_hashing.jl")
    include("test_boundary_extractor.jl")
    include("test_normaliser.jl")
    include("test_audio_fingerprint.jl")
    include("test_overlap_scorer.jl")
    include("test_overlap_graph.jl")
    include("test_assembler.jl")
    include("test_trimmer.jl")
    include("test_reencoder.jl")
    include("test_reporter.jl")
    include("test_hints.jl")
    include("test_cli.jl")
    include("test_integration.jl")
    include("test_frame_rate.jl")
    include("test_mixed_inputs.jl")
    include("test_long_overlap.jl")
end
