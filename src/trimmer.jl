struct TrimSpec
    source_path::String
    start_frame::Int
    end_frame::Int
end

## Each fragment's end is always its own natural end (scaled), never the
## start of its overlap with the next fragment: the overlap must be kept by
## exactly one side of a transition, and the convention here is that the
## earlier fragment's copy is the one retained, so only a fragment's START
## is trimmed (to skip its own copy of the overlap with the PREVIOUS
## fragment). Trimming both a "from" fragment's end AND the next fragment's
## start at the same overlap drops that overlap's frames entirely instead
## of keeping them once.
function compute_trim_specs(fragments::Vector{NormalisedFragment}, result::AssemblyResult)
    specs = TrimSpec[]
    cuts_by_from = Dict(c.from => c for c in result.cuts)
    for (i, frag_idx) in enumerate(result.order)
        nf = fragments[frag_idx]
        start_frame = i == 1 ? 0 : round(Int, cuts_by_from[result.order[i - 1]].cut_frame_to * nf.time_scale)
        end_frame = round(Int, nf.info.frame_count * nf.time_scale)
        push!(specs, TrimSpec(nf.source_path, start_frame, end_frame))
    end
    return specs
end
