using DSP

struct AudioOffsetCandidate
    overlap_samples::Int
    score::Float64
end

## Cross-correlates `tail` (from the end of one fragment) against `head`
## (from the start of another) via DSP.jl's tested `xcorr`. The peak lag
## `offset` satisfies `length(tail) - offset == overlap_samples`, i.e. the
## number of samples at the very end of `tail` that reappear at the very
## start of `head`. Verified against a hand-constructed known-overlap case
## during planning: length(tail)=800, true overlap=300 recovers offset=500,
## overlap_samples=300 exactly.
## Clamped to length(head), not min(length(tail), length(head)): once h > 0,
## overlap_samples means h + k, bounded only by how long head itself is, not
## by tail's length (tail's length bounded the OLD h = 0-only meaning, where
## overlap_samples was a suffix of tail; it does not bound h + k).
function cross_correlate_audio(tail::Vector{Float64}, head::Vector{Float64})
    if isempty(tail) || isempty(head)
        return AudioOffsetCandidate(0, 0.0)
    end
    c = xcorr(tail, head; padmode=:longest)
    best_idx = argmax(c)
    ## `padmode=:longest` pads both inputs to the longer length, so zero lag
    ## sits at index max(length(tail), length(head)), not length(head).
    offset = best_idx - max(length(tail), length(head))
    overlap_samples = length(tail) - offset
    norm_a = sqrt(sum(abs2, tail))
    norm_b = sqrt(sum(abs2, head))
    score = (norm_a > 0 && norm_b > 0) ? c[best_idx] / (norm_a * norm_b) : 0.0
    return AudioOffsetCandidate(clamp(overlap_samples, 0, length(head)), score)
end
