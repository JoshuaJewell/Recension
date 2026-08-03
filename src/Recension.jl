module Recension

using Graphs

include("prober.jl")
include("hashing.jl")
include("boundary_extractor.jl")
include("normaliser.jl")
include("audio_fingerprint.jl")
include("overlap_scorer.jl")
include("overlap_graph.jl")
include("assembler.jl")
include("trimmer.jl")
include("reencoder.jl")
include("reporter.jl")
include("hints.jl")
include("cli.jl")

end # module Recension
