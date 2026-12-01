using ArgParse

function parse_cli_args(args::Vector{String})
    s = ArgParseSettings(prog="recension")
    @add_arg_table! s begin
        "assemble"
            action = :command
            help = "Assemble a directory of overlapping fragments into one video"
    end
    @add_arg_table! s["assemble"] begin
        "fragments_dir"
            help = "Directory containing the fragment video files"
            required = true
        "-o", "--output"
            help = "Path to write the assembled output video"
            required = true
        "--normalise"
            help = "consistent or preserve"
            default = "consistent"
        "--min-confidence"
            arg_type = Float64
            default = 0.6
        "--hints"
            help = "\"filename\" to derive order from digits in each fragment's own filename, or a path to an explicit ordering hints file"
            arg_type = String
            default = nothing
        "--max-rewind"
            help = "seconds of rewind (replayed content at a fragment's head) to search for, before giving up on that pair"
            arg_type = Float64
            default = 90.0
    end
    return parse_args(args, s)
end

function list_fragment_files(dir::String)
    isdir(dir) || error("fragments directory not found: $(dir)")
    exts = (".mp4", ".mov", ".mkv", ".avi")
    files = [joinpath(dir, f) for f in readdir(dir) if any(e -> endswith(lowercase(f), e), exts)]
    sort!(files)
    return files
end

const REWIND_AUDIO_FLOOR = 0.3

## Both constants below gate acceptance of an uncorroborated Stage 2
## candidate (one score_pair finds without any audio_hint - see score_pair's
## own comment for why every Stage 2 candidate is uncorroborated by
## construction). Chosen empirically against this project's own regression
## suite, not guessed: dumping score_all_pairs' raw candidates directly
## (before either floor existed) across the five fixtures that regressed
## when Stage 2 first ran unconditionally showed two DISTINCT shapes of
## coincidental match in this project's low-diversity synthetic fixtures
## (see generator.jl), neither of which LENGTH_PENALTY's mild per-k discount
## (overlap_scorer.jl) rules out on its own:
##   - short-but-near-perfect: k as low as 6-11 frames at combined
##     confidence up to ~0.996 (e.g. a 7-frame match at 0.996 between two
##     genuinely unrelated fragments sharing a repeating ffmpeg test
##     pattern);
##   - long-but-middling: k up to 60 frames (the ceiling: tails[i] is
##     always exactly window_frames=60 hashes, so no Stage 2 candidate can
##     ever exceed that) at combined confidence only ~0.81-0.87, arising
##     because widening Stage 2's head window purely grows the (h, k)
##     search space searched from the SAME frame-0 start, and over enough
##     (h, k) cells this project's low-diversity fixtures reliably turn up
##     an increasingly long coincidental run - independent of
##     STAGE2_MIN_OVERLAP_FRAMES, since widening resumes whenever a
##     candidate is rejected, and the ceiling itself was reached by the
##     second widening round in the worst observed case.
## A single floor cannot exclude both shapes AND still admit the real-world
## motivating cases (genuine matches reported at k=37/confidence 0.918 and
## k=62/confidence 0.958): every fixture's short-shape match is easily
## excluded by a length floor comfortably below 37 (the highest observed
## was k=11), but the long-shape match's confidence (~0.81-0.87, comfortably
## below the real-world 0.918/0.958) is what actually separates it from a
## genuine rewind - no length floor at or below the k<=60 ceiling can, since
## the long-shape match reaches that ceiling itself. Hence two constants,
## each targeting the failure mode the other cannot:
const STAGE2_MIN_OVERLAP_FRAMES = 25
const STAGE2_CONFIDENCE_FLOOR = 0.88

## A Stage 2 candidate is always uncorroborated (score_pair never passes it
## an audio_hint), so this is the bar every Stage 2 candidate must clear in
## place of the audio corroboration Stage 0/1 candidates carry instead. A
## standalone predicate rather than an inline check so it can be exercised
## directly against hand-built candidates in tests, without going through
## score_pair's own ffmpeg-backed widening loop.
stage2_acceptable(c::OverlapCandidate) =
    c.overlap_frames >= STAGE2_MIN_OVERLAP_FRAMES && c.combined_confidence >= STAGE2_CONFIDENCE_FLOOR

## cross_correlate_audio's raw score is depressed by how much wider `head`
## is than `tail`: its denominator (norm_a * norm_b) grows with
## length(head) while its numerator is bounded by however many samples are
## genuinely duplicated, so the SAME genuine overlap scores lower purely
## because Stage 1 below correlates a fixed window_s-wide tail against a
## much wider (max_rewind_s-sized) head. Verified empirically with
## synthetic coherent chirp signals (this project's own sin(1000*t*t)
## style, not i.i.d. noise): for a genuine duplicate of k samples embedded
## in a window_s-wide tail, score consistently tracks
## `k / sqrt(length(tail) * length(head))` to within noise, for k ranging
## from a small fraction of the tail window up to the whole of it, and for
## the duplicate sitting anywhere within head, not only at its start.
## Dividing by `attainable = sqrt(length(tail) / length(head))` (the
## ceiling reachable when k == length(tail), i.e. the entire tail window is
## duplicated content) recovers `rescaled_score = score / attainable ~=
## k / length(tail)`, which no longer depends on length(head)/max_rewind_s
## at all: it is exactly what raw score would already have been had head
## been exactly tail's own length. This restores REWIND_AUDIO_FLOOR to a
## meaningful, max-rewind-independent threshold. It does NOT lower the bar
## for a genuinely short overlap: a rewind spanning less than
## REWIND_AUDIO_FLOOR * window_s of genuinely duplicated content (under
## ~0.9s at the current 0.3 floor and 3.0s window) still will not clear the
## floor at any max_rewind_s - that limitation already existed whenever
## max_rewind_s happened to be small, and this fix only removes the
## spurious extra penalty max_rewind_s was otherwise adding on top of it.
function rescale_audio_hint(hint::AudioOffsetCandidate, tail::Vector{Float64}, head::Vector{Float64})
    (isempty(tail) || isempty(head)) && return hint
    attainable = sqrt(length(tail) / length(head))
    ## Clamped to 1.0: the k/sqrt(len_tail*len_head) law this rescaling
    ## assumes only holds under roughly uniform energy across head: a head
    ## window with an unusually loud duplicated span against a quiet
    ## remainder can otherwise push the rescaled value past 1.0, which
    ## would inflate combined_confidence beyond what raw score ever could
    ## and, in an extreme case, satisfy min_confidence on audio alone. A raw
    ## correlation score can never itself exceed 1.0, so clamping the
    ## rescaled proxy to the same bound is conservative, not a new
    ## restriction: it only ever pulls an over-optimistic estimate back
    ## down, never a correct one.
    return AudioOffsetCandidate(hint.overlap_samples, min(1.0, hint.score / attainable))
end

## Extracts boundary hashes/audio for every fragment once, then scores every
## ordered pair whose fragments are distinct. For the "medium, but flexible"
## scale target from the spec, this stays O(n^2) pairwise comparisons over
## cheap boundary-window data rather than full-fragment decode; still the
## simplest correct approach, revisit with hash-bucket pre-filtering if it
## becomes a bottleneck in practice.
##
## `wide_head_audio` (Stage 1's max-rewind-sized head audio window) depends
## only on the fragment `j`, so it is extracted once here per fragment,
## same as tails/heads/tail_audio/head_audio, rather than once per (i, j)
## pair inside score_pair - avoiding an O(n^2) re-extraction of data that is
## actually only O(n). `stage2_cache` gives Stage 2's widened head-hash
## windows the same treatment despite depending on window size as well as
## `j`: it is a plain memo table keyed by (j, window_size), owned here and
## threaded into every score_pair call, so the first pair to need a given
## (j, window_size) extracts and hashes it once, and every subsequent pair
## targeting the same j reuses that result instead of re-running ffmpeg.
function score_all_pairs(normalised::Vector{NormalisedFragment}, min_confidence::Float64;
                          window_frames::Int=60, window_s::Float64=3.0, max_rewind_s::Float64=90.0)
    n = length(normalised)
    tails = Vector{Vector{UInt64}}(undef, n)
    heads = Vector{Vector{UInt64}}(undef, n)
    tail_audio = Vector{Vector{Float64}}(undef, n)
    head_audio = Vector{Vector{Float64}}(undef, n)
    wide_head_audio = Vector{Vector{Float64}}(undef, n)

    for i in 1:n
        info = normalised[i].info
        path = normalised[i].working_path
        tails[i] = [dhash(f) for f in extract_boundary_frames(path, info, :tail, window_frames)]
        heads[i] = [dhash(f) for f in extract_boundary_frames(path, info, :head, window_frames)]
        tail_audio[i] = extract_boundary_audio(path, info, :tail, window_s)
        head_audio[i] = extract_boundary_audio(path, info, :head, window_s)
        wide_head_audio[i] = extract_boundary_audio(path, info, :head, max_rewind_s)
    end

    stage2_cache = Dict{Tuple{Int,Int}, Vector{UInt64}}()
    candidates = OverlapCandidate[]
    for i in 1:n, j in 1:n
        i == j && continue
        cand = score_pair(i, j, normalised, tails, heads, tail_audio, head_audio, wide_head_audio, stage2_cache,
                           min_confidence, window_frames, max_rewind_s)
        cand !== nothing && push!(candidates, cand)
    end
    return candidates
end

## A candidate found by searching a head window that itself starts at
## start_offset (not frame 0) reports head_offset_frames and cut_frame_to
## relative to that window's own start, not to the fragment's frame 0. This
## shifts both back onto the fragment's absolute frame axis, which is what
## OverlapCandidate's fields are documented to mean everywhere else.
function shift_head_offset(c::OverlapCandidate, start_offset::Int)
    start_offset == 0 && return c
    return OverlapCandidate(c.from, c.to, c.overlap_frames, c.cut_frame_from, c.cut_frame_to + start_offset,
                             c.visual_confidence, c.audio_confidence, c.combined_confidence,
                             c.hint_agreement, c.hint_assisted, c.head_offset_frames + start_offset)
end

## Stage 0 sees overlaps only up to the tail window (window_frames). A true
## overlap longer than that still matches at head offset 0, one window too
## early or as a short near-tie (neighbouring frames hash alike), and the
## output then plays the difference twice (3 s overlaps: 30 repeated frames
## per 750 at 25 fps, 297 per 1800 at 60 fps). So when the boundary audio
## (score >= REWIND_AUDIO_FLOOR) puts the overlap at the window or beyond - or,
## for a pair without audio, Stage 0's winner fills the whole window - slide
## that full window further into `to`'s head and keep the offset h whose
## frames match best, if it beats Stage 0 by EXTEND_MARGIN (static footage,
## where every offset matches about equally, keeps Stage 0's answer and so
## drops nothing). The overlap is then h + window frames, and `to` starts right
## after it. The head window doubles (sharing Stage 2's cache) until an
## offset clears the margin in the near half of what was searched, or the
## fragment's head or max_rewind_frames is exhausted.
## Otherwise, and whenever no offset beats Stage 0 by the margin, Stage 0's
## candidate is returned unchanged.
const EXTEND_MARGIN = 0.02

function extend_full_window_match(c::OverlapCandidate, i::Int, j::Int, normalised::Vector{NormalisedFragment},
                                  tails::Vector{Vector{UInt64}}, stage2_cache::Dict{Tuple{Int,Int}, Vector{UInt64}},
                                  max_rewind_frames::Int, may_be_longer::Bool)
    tail = tails[i]
    w = length(tail)
    (w == 0 || c.head_offset_frames != 0 || !may_be_longer) && return c
    full_window_confidence(heads, h) = 1.0 - sum(hamming_distance(tail[t], heads[h + t]) for t in 1:w) / (64.0 * w)
    best_h, best_conf = 0, c.visual_confidence
    size = 2 * w
    while true
        capped = min(size, max_rewind_frames + w)
        heads = get!(stage2_cache, (j, capped)) do
            [dhash(f) for f in extract_boundary_frames(normalised[j].working_path, normalised[j].info, :head, capped)]
        end
        for h in 1:(length(heads) - w)
            conf = full_window_confidence(heads, h)
            conf > best_conf && ((best_h, best_conf) = (h, conf))
        end
        searched = length(heads) - w
        found = best_h > 0 && best_conf >= c.visual_confidence + EXTEND_MARGIN
        ((found && best_h <= searched ÷ 2) || length(heads) < capped || capped >= max_rewind_frames + w) && break
        size *= 2
    end
    (best_h == 0 || best_conf < c.visual_confidence + EXTEND_MARGIN) && return c
    overlap = w + best_h
    report_progress("overlap $i -> $j is longer than the $w-frame window: $overlap frames " *
                    "(match $(round(best_conf; digits=3)) there; Stage 0 had $(c.overlap_frames) at $(round(c.visual_confidence; digits=3)))")
    # Only where to cut changes: the confidences stay Stage 0's, so edge ranking,
    # ties and ambiguity reports are exactly as before.
    return OverlapCandidate(c.from, c.to, overlap, max(0, normalised[i].info.frame_count - overlap), overlap,
                            c.visual_confidence, c.audio_confidence, c.combined_confidence, nothing, false, 0)
end

## Stage 0 (today's path, unchanged cost): head_offsets=[0] on the existing
## default-size window. Stage 1 (audio-guided), only when both fragments
## have audio: cross-correlates a wide head-audio window (sized from
## max_rewind_s) against the existing small tail-audio window to estimate
## the rewind boundary, then searches a small local video window positioned
## there, itself capped so it can never reach past max_rewind_s converted
## to frames. Stage 2 (expanding visual fallback): doubles the extracted
## head window up to max_rewind_s converted to frames, run for every pair
## Stage 0/1 left unresolved, audio or no audio alike - unlike Stage 1's
## audio floor, a weak or simply wrong audio estimate at this particular
## pair is no longer treated as proof no genuine overlap exists, since
## real-world footage has been observed where it is not. A Stage 2
## candidate is always uncorroborated (it never carries an audio_hint), so
## it must also clear STAGE2_MIN_OVERLAP_FRAMES and STAGE2_CONFIDENCE_FLOOR,
## not merely min_confidence, before being accepted; see their shared
## comment above for why both are needed. Cheapest first; each stage only
## runs when the previous one found nothing.
function score_pair(i::Int, j::Int, normalised::Vector{NormalisedFragment},
                     tails::Vector{Vector{UInt64}}, heads::Vector{Vector{UInt64}},
                     tail_audio::Vector{Vector{Float64}}, head_audio::Vector{Vector{Float64}},
                     wide_head_audio::Vector{Vector{Float64}}, stage2_cache::Dict{Tuple{Int,Int}, Vector{UInt64}},
                     min_confidence::Float64, window_frames::Int, max_rewind_s::Float64)
    from_info = normalised[i].info
    to_info = normalised[j].info
    max_rewind_frames = round(Int, max_rewind_s * to_info.fps)

    audio_hint0 = (!isempty(tail_audio[i]) && !isempty(head_audio[j])) ?
        cross_correlate_audio(tail_audio[i], head_audio[j]) : nothing
    expected_overlap_frames0 = audio_hint0 === nothing ? nothing :
        round(Int, audio_hint0.overlap_samples / BOUNDARY_AUDIO_SAMPLE_RATE * from_info.fps)

    stage0 = score_overlap(i, j, tails[i], from_info.frame_count, heads[j];
                            audio_hint=audio_hint0, min_confidence=min_confidence,
                            expected_overlap_frames=expected_overlap_frames0)
    if stage0 !== nothing
        # With audio on both sides, only the audio may say the overlap runs past the window (a
        # visual near-match between unrelated low-detail clips can fill it too); without
        # audio, a Stage 0 match filling the whole window is the only sign.
        may_be_longer = audio_hint0 === nothing ? stage0.overlap_frames >= length(tails[i]) :
            audio_hint0.score >= REWIND_AUDIO_FLOOR && expected_overlap_frames0 >= length(tails[i])
        return extend_full_window_match(stage0, i, j, normalised, tails, stage2_cache, max_rewind_frames, may_be_longer)
    end

    if from_info.has_audio && to_info.has_audio
        wide_hint = cross_correlate_audio(tail_audio[i], wide_head_audio[j])
        rescaled_hint = rescale_audio_hint(wide_hint, tail_audio[i], wide_head_audio[j])
        if rescaled_hint.score >= REWIND_AUDIO_FLOOR
            estimated_offset = round(Int, wide_hint.overlap_samples / BOUNDARY_AUDIO_SAMPLE_RATE * to_info.fps)
            # A local window with window_frames of margin on either side of
            # the coarse audio estimate, to absorb realistic estimation
            # error without needing to widen further - clamped so neither
            # its start nor its far edge can reach past max_rewind_frames,
            # the same cap Stage 2 enforces on its own widening window
            # below. Without this, an audio estimate landing near or beyond
            # the nominal cap could still let the video search find (and
            # accept) a rewind further back than --max-rewind was asked to
            # tolerate.
            local_start = clamp(estimated_offset - window_frames, 0, max_rewind_frames)
            local_window_size = min(2 * window_frames, max_rewind_frames - local_start)
            if local_window_size > 0
                local_heads = [dhash(f) for f in extract_boundary_frames(normalised[j].working_path, to_info, :head,
                                                                           local_window_size; start_offset=local_start)]
                stage1 = score_overlap(i, j, tails[i], from_info.frame_count, local_heads;
                                        audio_hint=rescaled_hint, min_confidence=min_confidence,
                                        head_offsets=0:max(0, length(local_heads) - 1))
                stage1 !== nothing && return shift_head_offset(stage1, local_start)
            end
        end
    end

    # Stage 2 used to be skipped outright whenever both fragments have
    # audio, on the reasoning that Stage 1's wide cross-correlation had
    # already scanned virtually the whole candidate range and found no
    # acceptable correlation, taken as strong negative evidence that no
    # genuine overlap exists anywhere between this pair. Real-world footage
    # falsified that reasoning: Stage 1's audio estimate can be simply wrong
    # at a particular reel-swap point (essentially uncorrelated noise
    # there, not just weak), while Stage 2's own visual search would have
    # found a strong, genuine match. Stage 2 therefore now runs for every
    # pair Stage 0/1 left unresolved, regardless of audio, but every Stage 2
    # candidate is by construction uncorroborated - it never passes an
    # audio_hint into score_overlap - so STAGE2_MIN_OVERLAP_FRAMES and
    # STAGE2_CONFIDENCE_FLOOR below guard the same failure mode the old
    # blanket gate was protecting against, without disabling the search for
    # a whole class of pairs.
    window_size = window_frames
    while true
        capped_size = min(window_size, max_rewind_frames)
        # (j, capped_size) depends on neither i nor anything else pair-
        # specific, so every other fragment searching against the same
        # j reuses this extraction/hash instead of re-running ffmpeg for
        # a window it has already computed.
        wide_heads = get!(stage2_cache, (j, capped_size)) do
            [dhash(f) for f in extract_boundary_frames(normalised[j].working_path, to_info, :head, capped_size)]
        end
        stage2 = score_overlap(i, j, tails[i], from_info.frame_count, wide_heads;
                                min_confidence=min_confidence, head_offsets=0:max(0, length(wide_heads) - 1))
        # A Stage 2 candidate carries no audio_hint, so it is always
        # uncorroborated: stage2_acceptable must hold, not just
        # min_confidence, or it is rejected exactly as a candidate that
        # fails min_confidence is rejected - the loop keeps widening the
        # search window (if a larger one remains) rather than settling for
        # an uncorroborated match that clears min_confidence alone.
        if stage2 !== nothing && stage2_acceptable(stage2)
            return stage2
        end
        capped_size >= max_rewind_frames && break
        window_size *= 2
    end

    return nothing
end

## Plain stderr progress line, not the Logging stdlib: a long assemble run
## has no other feedback otherwise, and this needs nothing more than a
## human glancing at a terminal to know it is not hung.
report_progress(msg::String) = println(stderr, "recension: ", msg)

## Returns an `Int` exit code rather than `nothing` so the CLI entry point
## can distinguish a clean assembly (0) from one that succeeded but still
## flagged orphans and/or ambiguities (2) that the caller may want to treat
## as a non-zero-but-not-fatal outcome.
function main(args::Vector{String}=ARGS)::Int
    parsed = parse_cli_args(args)
    parsed["%COMMAND%"] == "assemble" || error("unknown command")
    opts = parsed["assemble"]

    opts["normalise"] in ("consistent", "preserve") ||
        error("invalid --normalise value: \"$(opts["normalise"])\" (expected \"consistent\" or \"preserve\")")

    fragment_paths = list_fragment_files(opts["fragments_dir"])
    isempty(fragment_paths) && error("no fragment files found in $(opts["fragments_dir"])")

    hint_ranks = opts["hints"] === nothing ? nothing : build_hint_ranks(fragment_paths, opts["hints"])

    report_progress("Probing $(length(fragment_paths)) fragment(s)")
    fragment_infos = probe_fragment.(fragment_paths)

    report_progress("Normalising fragments")
    mode = Symbol(opts["normalise"])
    workdir = mktempdir()
    normalised = normalise_fragments(fragment_infos, workdir; mode=mode)

    normalisation_notes = String[]
    for (orig, nf) in zip(fragment_infos, normalised)
        if orig.fps != nf.info.fps || orig.width != nf.info.width || orig.height != nf.info.height
            push!(normalisation_notes, "fragment $(orig.path): resampled to $(nf.info.fps)fps/$(nf.info.width)x$(nf.info.height)")
        end
    end

    report_progress("Scoring candidate overlaps between $(length(normalised)) fragment(s)")
    candidates = score_all_pairs(normalised, opts["min-confidence"]; max_rewind_s=opts["max-rewind"])

    report_progress("Building overlap graph from $(length(candidates)) candidate edge(s)")
    graph = build_overlap_graph(length(normalised), candidates)

    report_progress("Assembling layout")
    result = assemble_layout(graph; hint_ranks=hint_ranks)

    report_progress("Trimming and rendering output to $(opts["output"])")
    trims = compute_trim_specs(normalised, result)
    render_output(trims, opts["output"]; fps=normalised[1].info.fps,
                  width=normalised[1].info.width, height=normalised[1].info.height,
                  with_audio=all(normalised[i].info.has_audio for i in result.order))

    report_progress("Writing report")
    out_dir = dirname(abspath(opts["output"]))
    write_report(joinpath(out_dir, "report.json"), joinpath(out_dir, "report.txt"),
                 fragment_infos, result, normalisation_notes)

    return (isempty(result.orphans) && isempty(result.branch_points)) ? 0 : 2
end
