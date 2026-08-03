struct OverlapCandidate
    from::Int
    to::Int
    overlap_frames::Int
    cut_frame_from::Int
    cut_frame_to::Int
    visual_confidence::Float64
    audio_confidence::Union{Float64,Nothing}
    combined_confidence::Float64
    hint_agreement::Union{Int,Nothing}
    hint_assisted::Bool
    head_offset_frames::Int
end

## Preserves every existing 8-argument call site (score_overlap's own
## return below, and every test file written before hints existed):
## hint_agreement and hint_assisted are populated only by the assembler,
## when it commits a winning edge, so a candidate as constructed by the
## scorer always defaults to "no hint involvement". head_offset_frames
## defaults to 0, matching every candidate found before rewind offsets
## existed.
OverlapCandidate(from::Int, to::Int, overlap_frames::Int, cut_frame_from::Int, cut_frame_to::Int,
                  visual_confidence::Float64, audio_confidence::Union{Float64,Nothing}, combined_confidence::Float64) =
    OverlapCandidate(from, to, overlap_frames, cut_frame_from, cut_frame_to, visual_confidence,
                      audio_confidence, combined_confidence, nothing, false, 0)

## Preserves every existing 10-argument call site (the assembler's own
## hint-carrying reconstruction before this task, and every pre-rewind
## test that builds a fully hint-populated candidate directly):
## head_offset_frames defaults to 0.
OverlapCandidate(from::Int, to::Int, overlap_frames::Int, cut_frame_from::Int, cut_frame_to::Int,
                  visual_confidence::Float64, audio_confidence::Union{Float64,Nothing}, combined_confidence::Float64,
                  hint_agreement::Union{Int,Nothing}, hint_assisted::Bool) =
    OverlapCandidate(from, to, overlap_frames, cut_frame_from, cut_frame_to, visual_confidence,
                      audio_confidence, combined_confidence, hint_agreement, hint_assisted, 0)

const AUDIO_WEIGHT = 0.2
const AUDIO_FLOOR = 0.1
const LENGTH_PENALTY = 0.5
const AUDIO_TIE_MARGIN = 0.01

## Slides candidate overlap lengths k = 1..min(length(tail_hashes),
## length(head_hashes)) and compares `tail_hashes[end-k+1:end]` against
## `head_hashes[1:k]`. The primary winner maximises `raw_confidence(k) -
## LENGTH_PENALTY/k`, not raw confidence alone: raw confidence is a MEAN
## Hamming distance, so a short match needs far less evidence to look
## perfect than a long one does, and picking purely on raw confidence lets
## a coincidental few-frame match beat a genuine longer overlap that
## carries a small, expected amount of re-encoding noise.
##
## When an audio-derived `expected_overlap_frames` is available, it is used
## ONLY to break a genuine near-tie: among the k values whose length-
## adjusted score is within `AUDIO_TIE_MARGIN` of the best, pick whichever
## is closest to the audio estimate. If the length-adjusted best is not
## genuinely tied with anything (the common case for a clear match), audio
## has no say at all. An earlier version of this function let audio
## contribute as a flat additive term instead; that was found to let a
## realistic amount of audio estimation error (a few hundred milliseconds)
## override an ALREADY-CORRECT length-adjusted visual decision, silently
## producing a wrong splice reported at maximal `visual_confidence`. Gating
## audio to genuine ties only gives a structural guarantee that cannot
## happen: audio can never move the winner away from a length-adjusted
## score that already beats every other candidate by more than the margin.
## An even earlier version used a hard minimum-length floor and a hard
## audio-derived search window instead of a penalty; both excluded
## candidate k values outright, which meant a genuinely short true overlap
## with no audio available could be excluded entirely, leaving a spurious
## longer match to win by default - a worse failure than the one being
## fixed. Never excluding a k outright, only discouraging or tie-breaking,
## is what avoids that regression.
##
## Returns `nothing` if no length clears `min_confidence`, or if audio is
## available but its confidence falls below `AUDIO_FLOOR`: audio
## cross-correlation on a genuinely non-overlapping pair is close to zero
## even when a coincidental visual hash collision inflates that pair's
## visual confidence, so a very low audio score is treated as a veto
## rather than being diluted into the weighted blend. `visual_confidence`
## on the returned candidate is the RAW confidence at the winning k, not
## the length-adjusted score used only to select it - the adjustment is a
## selection heuristic, not a meaningful confidence value to report.
##
## score_overlap gains a head_offsets keyword and now searches the full
## (h, k) grid: for each h in head_offsets, k still ranges 1:min(length(
## tail_hashes), length(head_hashes) - h). LENGTH_PENALTY and the
## AUDIO_TIE_MARGIN contention-set logic below apply over the best-adjusted
## cell of the whole grid, not just the best entry of a single row. The
## default head_offsets=[0] makes this identical, cell for cell, to the
## pre-rewind single-k search: h is fixed at 0 and k still runs 1:max_k in
## ascending order, so every existing regression test's exact tie-break
## outcome is preserved.
function score_overlap(from::Int, to::Int, tail_hashes::Vector{UInt64}, from_frame_count::Int,
                        head_hashes::Vector{UInt64};
                        audio_hint::Union{AudioOffsetCandidate,Nothing}=nothing,
                        expected_overlap_frames::Union{Int,Nothing}=nothing,
                        min_confidence::Float64=0.6,
                        head_offsets::AbstractVector{Int}=[0])
    cells = Tuple{Int,Int}[]
    confidences = Float64[]
    adjusted = Float64[]
    best_idx = 0
    best_adjusted = -Inf
    for h in head_offsets
        max_k = min(length(tail_hashes), length(head_hashes) - h)
        max_k < 1 && continue
        for k in 1:max_k
            tail_slice = @view tail_hashes[end - k + 1:end]
            head_slice = @view head_hashes[h + 1:h + k]
            total_dist = sum(hamming_distance(tail_slice[i], head_slice[i]) for i in 1:k)
            mean_dist = total_dist / k
            confidence = 1.0 - mean_dist / 64.0
            adj = confidence - LENGTH_PENALTY / k
            push!(cells, (h, k))
            push!(confidences, confidence)
            push!(adjusted, adj)
            if adj >= best_adjusted
                best_adjusted = adj
                best_idx = length(cells)
            end
        end
    end
    best_idx == 0 && return nothing

    if expected_overlap_frames !== nothing
        contender_idxs = [i for i in 1:length(cells) if adjusted[i] >= best_adjusted - AUDIO_TIE_MARGIN]
        if length(contender_idxs) > 1
            best_idx = contender_idxs[argmin([abs(cells[i][2] - expected_overlap_frames) for i in contender_idxs])]
        end
    end
    best_h, best_k = cells[best_idx]
    best_confidence = confidences[best_idx]

    audio_confidence = audio_hint === nothing ? nothing : audio_hint.score
    audio_confidence !== nothing && audio_confidence < AUDIO_FLOOR && return nothing
    combined = audio_confidence === nothing ? best_confidence : (1 - AUDIO_WEIGHT) * best_confidence + AUDIO_WEIGHT * audio_confidence

    combined < min_confidence && return nothing

    cut_from = from_frame_count - best_k
    cut_to = best_h + best_k
    return OverlapCandidate(from, to, best_k, cut_from, cut_to, best_confidence, audio_confidence, combined, nothing, false, best_h)
end
