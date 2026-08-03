# Rewind-splice offset search Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let Recension find a splice whose true overlap sits behind a
"rewind" block (replayed content at the head of the later fragment), not
only an overlap pinned at the head's frame zero, per
`docs/superpowers/specs/2026-08-01-recension-rewind-splice-design.md`.

**Architecture:** `OverlapCandidate` and `score_overlap` generalise from a
single overlap length `k` to a `(h, k)` grid, where `h` is the rewind
length. `cli.jl`'s `score_all_pairs` gains a three-stage per-pair search
(today's frame-0 search, an audio-guided boundary estimate, then an
expanding visual fallback), cheapest first, so the common frame-0 case pays
nothing extra.

**Tech Stack:** Julia 1.12, DSP.jl (`xcorr`), ffmpeg/ffprobe via `run`,
the existing `Recension` module structure.

## Global Constraints

- Every existing test in `test_overlap_scorer.jl` must keep passing
  unmodified: the default `head_offsets=[0]` must reproduce today's
  behaviour byte-for-byte.
- No symmetric tail-side offset search; the earlier fragment's tail is
  always trusted to end exactly at that fragment's last frame.
- The common case (true splice at the head's frame 0) must cost exactly
  what it costs today; extra extraction and scoring cost is only paid for
  pairs that actually need Stage 1 or Stage 2.
- Task 1's synthetic `overlap_samples == h + k` verification gates
  everything Stage 1 depends on. If it fails, stop and report back rather
  than reinterpreting the formula; do not proceed with Task 7's Stage 1
  code until this is resolved with the user.
- All code and comments follow this repository's existing house style:
  British English spellings, plain ASCII only, `##` for a section-heading
  comment and `#` for an ordinary one, no separator/banner comments, no
  blank line between a comment and the code it annotates.
- `OverlapCandidate`'s existing 8-argument and 10-argument constructors
  must keep working unmodified at every existing call site (both default
  `head_offset_frames` to `0`).

---

## Task 1: Verify the audio h + k boundary-estimate relationship, and fix the clamp bug it exposes

**Files:**
- Modify: `src/audio_fingerprint.jl`
- Test: `test/test_audio_fingerprint.jl`

**Interfaces:**
- Consumes: `Recension.cross_correlate_audio(tail::Vector{Float64}, head::Vector{Float64})
  -> AudioOffsetCandidate` (existing, `src/audio_fingerprint.jl`).
- Produces: a corrected `cross_correlate_audio` whose `overlap_samples` is
  no longer silently truncated whenever `h + k` exceeds `tail`'s own
  length, plus empirical confirmation that `AudioOffsetCandidate.overlap_samples`
  equals `h + k` in the general case. This gates whether Task 7's Stage 1
  may seed its boundary estimate directly from this value.

This is the first task in the plan, before any other file changes, per the
design spec: the spec's claim that `overlap_samples` generalises to `h + k`
is analysis, not something that has been run. During this plan's own
execution, verifying that claim (via a task reviewer's independent
stress-test, then the controller's own follow-up stress-tests at
Stage-1-realistic sample scales) surfaced a genuine, previously-unknown bug
in the existing function, not merely a statistical quirk: its final line
clamps the result to `min(length(tail), length(head))`. That bound is
correct only for the pre-rewind `h = 0` case, where the matched content is
literally a suffix of `tail`, so `overlap_samples` cannot exceed `tail`'s
own length. Once `h > 0`, `overlap_samples` means `h + k`, and `h` is
purely an offset within `head`, unrelated to how long `tail` is; bounding
it by `tail`'s length silently truncates the estimate whenever `h + k`
exceeds it, which Stage 1 will hit constantly in real use (a small fixed
tail window against a much wider head window). Widening the bound to
`length(head)` (the only length `h + k` is actually bounded by) was
verified, empirically, to fix the overwhelming majority of stress-tested
failures; the fix is part of this task, not deferred to Task 7, since it
is what Task 1's own verification exists to catch.

- [ ] **Step 1: Write the synthetic non-zero-h, unequal-length test**

Append to `test/test_audio_fingerprint.jl`, inside the existing
`@testset "AudioFingerprint"` block (after the existing assertions, do not
modify them):

```julia
    # Non-zero h, unequal tail/head lengths: the shape Stage 1 will
    # actually use (a short tail window against a much wider head window).
    # `overlap_content` is genuinely shared; `rewind_junk` sits in head
    # BEFORE it, so the true match starts h samples into head, not at its
    # very first sample.
    rewind_junk = randn(200)
    overlap_content2 = randn(300)
    a_before2 = randn(500)
    b_after2 = randn(500)
    tail2 = vcat(a_before2, overlap_content2)                  # length 800
    head2 = vcat(rewind_junk, overlap_content2, b_after2)      # length 1000

    result2 = Recension.cross_correlate_audio(tail2, head2)
    @test result2.overlap_samples == length(rewind_junk) + length(overlap_content2)

    # Regression test for the clamp bug found while verifying the above: h +
    # k can legitimately exceed tail's own length once h > 0, but the
    # function used to clamp its result to min(length(tail), length(head)),
    # silently truncating any estimate larger than tail. tail is
    # deliberately much shorter than the true h + k here (300 vs 1150) to
    # exercise exactly that case; against the old clamp this assertion
    # fails with overlap_samples == 300, not 1150.
    overlap_content3 = randn(150)
    rewind_junk3 = randn(1000)
    tail3 = vcat(randn(150), overlap_content3)                  # length 300
    head3 = vcat(rewind_junk3, overlap_content3, randn(200))    # length 1350

    result3 = Recension.cross_correlate_audio(tail3, head3)
    @test result3.overlap_samples == length(rewind_junk3) + length(overlap_content3)
```

- [ ] **Step 2: Run the test to verify the clamp-bug regression case fails**

```
julia --project=. -e 'using Test, Random; include("test/test_audio_fingerprint.jl")'
```

Expected: the pre-existing assertions and `result2`'s assertion PASS;
`result3`'s assertion FAILS (`overlap_samples == 300`, not the expected
`1150`), demonstrating the clamp bug against the unmodified function.

If `result2`'s assertion itself fails (not just `result3`'s), **stop here**
and report the actual value back before writing any Stage 1 code or the
clamp fix below: per the design spec, Stage 1 must then be scoped down to
only informing Stage 2's search order rather than seeding it directly,
which is a different (and currently undesigned) shape of change. Do not
guess at a replacement formula.

- [ ] **Step 3: Fix the clamp**

In `src/audio_fingerprint.jl`, in `cross_correlate_audio`, change the
final line:

```julia
    return AudioOffsetCandidate(clamp(overlap_samples, 0, length(head)), score)
```

(only the clamp's upper bound changes, from `min(length(tail), length(head))`
to `length(head)`; nothing else in the function changes). Also add one
sentence to the function's existing doc comment, directly after its
"Verified against a hand-constructed known-overlap case..." sentence:

```julia
## Clamped to length(head), not min(length(tail), length(head)): once h > 0,
## overlap_samples means h + k, bounded only by how long head itself is, not
## by tail's length (tail's length bounded the OLD h = 0-only meaning, where
## overlap_samples was a suffix of tail; it does not bound h + k).
```

- [ ] **Step 4: Run the test to verify it passes**

```
julia --project=. -e 'using Test, Random; include("test/test_audio_fingerprint.jl")'
```

Expected: PASS, all assertions including the new `result2` and `result3` ones.

- [ ] **Step 5: Stage (do not commit)**

```bash
git add src/audio_fingerprint.jl test/test_audio_fingerprint.jl
```

---

## Task 2: Generalise OverlapCandidate and score_overlap to the (h, k) grid

**Files:**
- Modify: `src/overlap_scorer.jl`
- Test: `test/test_overlap_scorer.jl`

**Interfaces:**
- Consumes: nothing new.
- Produces: `OverlapCandidate` gains field `head_offset_frames::Int`
  (11th field, after `hint_assisted`). `score_overlap` gains keyword
  `head_offsets::AbstractVector{Int}=[0]` and now returns a candidate
  whose `overlap_frames == k`, `cut_frame_to == h + k`, and
  `head_offset_frames == h` for the winning grid cell. Every later task
  that constructs an `OverlapCandidate` directly (Task 3's
  `with_hint_fields`, Task 6's tests) uses the new 11-argument form.

- [ ] **Step 1: Write the failing rewind-shaped grid-search test**

Append to `test/test_overlap_scorer.jl`, as a new top-level `@testset`
after the existing `"OverlapScorer"` block (do not modify anything inside
that existing block):

```julia
@testset "OverlapScorer head_offsets grid search" begin
    # tail's last 6 hashes are the genuine overlap; head has 8 hashes of
    # unrelated "rewind" content before that same genuine overlap begins,
    # so the true match sits at h=8, k=6, not h=0.
    #
    # rewind_junk is 8 hashes, not the 4 a first draft of this test used: at
    # length 4 (shorter than the 6-hash `shared` run), ANY h in 1..3 forces
    # the whole `shared` run to still land fully inside the window (since
    # the window's tail end coincides exactly with `shared`'s position in
    # head for h + k = 10), leaving only 1-3 "extra" positions compared
    # against a_only. Even with those extra positions maximally
    # (bit-complementarily) mismatched, contributing zero confidence, the
    # floor is still 6/9 = 0.667 at h=1 and 6/8 = 0.75 at h=2: both clear
    # min_confidence=0.6 regardless of what hash VALUES are chosen, since
    # this is a structural property of the array lengths, not a
    # bit-pattern coincidence (confirmed by executing the length-4 draft
    # directly: cand_restricted below still returned a candidate even with
    # fully complementary junk values, proving a value change alone cannot
    # fix it). Widening rewind_junk to 8 hashes pushes the true offset to
    # h=8, so that even the worst case within the tested head_offsets=0:2
    # range (h + k <= 2 + 9 = 11) can never reach far enough to embed the
    # full `shared` run (which needs h + k = 14): the restriction is then
    # genuinely, not just coincidentally, safe.
    shared = UInt64[0x1, 0x2, 0x3, 0x4, 0x5, 0x6]
    rewind_junk = UInt64[0xFFFFFFFFFFFFFFF8, 0xFFFFFFFFFFFFFFF9, 0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFB,
                          0xFFFFFFFFFFFFFFFC, 0xFFFFFFFFFFFFFFFD, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF]
    a_only = UInt64[0xAA, 0xAB, 0xAC]
    b_only = UInt64[0xBA, 0xBB, 0xBC]
    tail_hashes = vcat(a_only, shared)                # length 9
    head_hashes = vcat(rewind_junk, shared, b_only)   # length 17
    from_frame_count = 20

    cand = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes; head_offsets=0:8)
    @test cand !== nothing
    @test cand.head_offset_frames == 8
    @test cand.overlap_frames == 6
    @test cand.cut_frame_to == 14          # h + k
    @test cand.cut_frame_from == from_frame_count - 6
    @test cand.visual_confidence == 1.0

    # Restricting head_offsets to a range that excludes the true h=8 must
    # not find the rewind-offset overlap at all: the grid genuinely limits
    # what is searched, it is not silently exhaustive.
    cand_restricted = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes; head_offsets=0:2)
    @test cand_restricted === nothing

    # The default head_offsets=[0] must still reject this same rewind-shaped
    # pair outright, since the true overlap does not start at head[1]: this
    # is the "common case pays nothing extra, and finds nothing extra"
    # guarantee for a pair whose true splice needs Stage 1/2 to find.
    cand_default = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes)
    @test cand_default === nothing
end
```

- [ ] **Step 2: Run the test to verify it fails**

```
julia --project=. -e 'using Test; include("test/test_overlap_scorer.jl")'
```

Expected: FAIL, `score_overlap` has no `head_offsets` keyword yet and
`OverlapCandidate` has no `head_offset_frames` field yet.

- [ ] **Step 3: Add head_offset_frames to OverlapCandidate**

In `src/overlap_scorer.jl`, replace the struct definition and its two
existing outer constructors:

```julia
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
```

- [ ] **Step 4: Generalise score_overlap to the (h, k) grid**

In `src/overlap_scorer.jl`, replace the `score_overlap` function body
(keep the existing long doc comment above it, just add one paragraph to it
noting the generalisation):

```julia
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
```

- [ ] **Step 5: Run the full test file to verify everything passes**

```
julia --project=. -e 'using Test; include("test/test_overlap_scorer.jl")'
```

Expected: PASS, including every pre-existing assertion in the file
(the regression guarantee that `head_offsets=[0]` is additive).

- [ ] **Step 6: Stage (do not commit)**

```bash
git add src/overlap_scorer.jl test/test_overlap_scorer.jl
```

---

## Task 3: Preserve head_offset_frames through the assembler's hint tie-break

**Files:**
- Modify: `src/assembler.jl`
- Test: `test/test_assembler.jl`

**Interfaces:**
- Consumes: `OverlapCandidate` with `head_offset_frames` (Task 2).
- Produces: `with_hint_fields` no longer silently resets a winning
  candidate's `head_offset_frames` back to `0` when rebuilding it with
  hint fields filled in.

`with_hint_fields` reconstructs a fresh `OverlapCandidate` for every
winning edge, using the (still-supported) 10-argument constructor. Left
as-is, that constructor now defaults `head_offset_frames` to `0`, which
would silently discard the real rewind length of every splice that goes
through the assembler, exactly the field this whole feature exists to
report. This must be fixed explicitly, not left to the constructor's
default.

- [ ] **Step 1: Write the failing test**

Append to `test/test_assembler.jl`, as a new top-level `@testset` after
the existing `"Assembler hint tie-break"` block:

```julia
@testset "Assembler preserves head_offset_frames through with_hint_fields" begin
    rewind_edge = Recension.OverlapCandidate(1, 2, 6, 14, 10, 0.95, nothing, 0.95, nothing, false, 4)
    graph = Recension.build_overlap_graph(2, [rewind_edge])
    result = Recension.assemble_layout(graph)
    @test result.cuts[1].head_offset_frames == 4
    @test result.cuts[1].cut_frame_to == 10
end
```

- [ ] **Step 2: Run the test to verify it fails**

```
julia --project=. -e 'using Test; include("test/test_assembler.jl")'
```

Expected: FAIL, `result.cuts[1].head_offset_frames == 0`, not `4`.

- [ ] **Step 3: Fix with_hint_fields**

In `src/assembler.jl`, in `with_hint_fields`, change the return statement:

```julia
    return OverlapCandidate(c.from, c.to, c.overlap_frames, c.cut_frame_from, c.cut_frame_to,
                             c.visual_confidence, c.audio_confidence, c.combined_confidence, gap, assisted,
                             c.head_offset_frames)
```

- [ ] **Step 4: Run the test file to verify it passes**

```
julia --project=. -e 'using Test; include("test/test_assembler.jl")'
```

Expected: PASS, all tests in the file including the pre-existing ones.

- [ ] **Step 5: Stage (do not commit)**

```bash
git add src/assembler.jl test/test_assembler.jl
```

---

## Task 4: extract_boundary_frames gains a head-side start_offset

**Files:**
- Modify: `src/boundary_extractor.jl`
- Test: `test/test_boundary_extractor.jl`

**Interfaces:**
- Consumes: nothing new.
- Produces: `extract_boundary_frames(path, info, edge, window_frames; start_offset::Int=0)`.
  Meaningful only for `edge == :head`; `:tail` extraction is unchanged.
  Task 7's Stage 1 and Stage 2 both call this with `edge == :head` and a
  non-zero `start_offset`.

- [ ] **Step 1: Write the failing test**

Append to `test/test_boundary_extractor.jl`, inside the existing
`@testset "BoundaryExtractor"` block, after the existing assertions:

```julia
        # start_offset shifts the extracted head window forward; frames 30-34
        # (inside the smptebars segment) must differ from frames 0-4 (inside
        # the testsrc2 segment) and still be exactly window_frames long.
        offset_frames = Recension.extract_boundary_frames(src, info, :head, 5; start_offset=30)
        @test length(offset_frames) == 5
        @test offset_frames != head_frames

        # start_offset defaults to 0, so the un-offset call above is
        # unaffected: extracting from frame 0 still behaves exactly as
        # before this parameter existed.
        @test Recension.extract_boundary_frames(src, info, :head, 5) == head_frames

        # a start_offset near the fragment's own end clamps to whatever
        # remains, the same way an oversized window_frames already does.
        near_end = Recension.extract_boundary_frames(src, info, :head, 1000; start_offset=90)
        @test length(near_end) == info.frame_count - 90
```

- [ ] **Step 2: Run the test to verify it fails**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test; include("test/test_boundary_extractor.jl")'
```

Expected: FAIL, `extract_boundary_frames` has no `start_offset` keyword yet.

- [ ] **Step 3: Add start_offset to extract_boundary_frames**

In `src/boundary_extractor.jl`, replace the function:

```julia
## start_offset is meaningful only for edge == :head: it shifts the window's
## start forward by that many frames instead of always beginning at frame 0,
## so a caller can extract a local window positioned deeper into the
## fragment (the rewind-splice search's Stage 1/2 need this; :tail
## extraction has no equivalent, per the head-only scope decision in
## docs/superpowers/specs/2026-08-01-recension-rewind-splice-design.md).
function extract_boundary_frames(path::String, info::FragmentInfo, edge::Symbol, window_frames::Int; start_offset::Int=0)
    if edge == :head
        start_frame = start_offset
        n = max(0, min(window_frames, info.frame_count - start_frame))
    else
        n = min(window_frames, info.frame_count)
        start_frame = max(0, info.frame_count - n)
    end
    end_frame = start_frame + n
    return mktempdir() do dir
        vf = "trim=start_frame=$start_frame:end_frame=$end_frame,setpts=PTS-STARTPTS"
        pattern = joinpath(dir, "f_%04d.png")
        run(`ffmpeg -y -loglevel error -i $path -vf $vf $pattern`)
        files = sort(filter(f -> endswith(f, ".png"), readdir(dir; join=true)))
        return [load(f) for f in files]
    end
end
```

- [ ] **Step 4: Run the test file to verify it passes**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test; include("test/test_boundary_extractor.jl")'
```

Expected: PASS, all tests in the file.

- [ ] **Step 5: Stage (do not commit)**

```bash
git add src/boundary_extractor.jl test/test_boundary_extractor.jl
```

---

## Task 5: Fixture generator gains a rewind_frames option

**Files:**
- Modify: `test/fixtures/generator.jl`
- Test: `test/test_generator.jl`

**Interfaces:**
- Consumes: nothing new.
- Produces: `splice_fragments(...; rewind_frames::Int=0, ...)`. When
  `rewind_frames > 0`, fragment 2's extraction window is widened backwards
  by that many source frames (video and audio both, since both are
  derived from the same widened `(start_frame, end_frame)` pair), so its
  head replays `rewind_frames` frames of source content that already
  appeared inside fragment 1, ahead of the genuine `overlap_frames`-length
  shared block. Task 7 and Task 8 both use this to build rewind fixtures.

- [ ] **Step 1: Write the failing tests**

Append to `test/test_generator.jl`, inside the existing
`@testset "Fixtures"` block's `mktempdir() do dir ... end`, after the
existing assertions:

```julia
        plain_dir = joinpath(dir, "plain_for_rewind")
        plain_specs = splice_fragments(src, plain_dir; n_fragments=3, overlap_frames=10, fps=25, with_audio=true)

        rewind_dir = joinpath(dir, "rewind")
        rewind_specs = splice_fragments(src, rewind_dir; n_fragments=3, overlap_frames=10, fps=25, with_audio=true, rewind_frames=20)

        # Fragment 2 alone is widened backwards by exactly rewind_frames;
        # fragments 1 and 3 are untouched.
        @test rewind_specs[1].start_frame == plain_specs[1].start_frame
        @test rewind_specs[1].end_frame == plain_specs[1].end_frame
        @test rewind_specs[3].start_frame == plain_specs[3].start_frame
        @test rewind_specs[3].end_frame == plain_specs[3].end_frame
        @test rewind_specs[2].start_frame == plain_specs[2].start_frame - 20
        @test rewind_specs[2].end_frame == plain_specs[2].end_frame
        @test probe_frame_count(rewind_specs[2].path) == rewind_specs[2].end_frame - rewind_specs[2].start_frame

        toolarge_dir = joinpath(dir, "toolarge")
        @test_throws ErrorException splice_fragments(src, toolarge_dir; n_fragments=3, overlap_frames=10, fps=25, with_audio=true, rewind_frames=100000)
```

- [ ] **Step 2: Run the test to verify it fails**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test; include("test/test_generator.jl")'
```

Expected: FAIL, `splice_fragments` has no `rewind_frames` keyword yet.

- [ ] **Step 3: Add rewind_frames to splice_fragments**

In `test/fixtures/generator.jl`, update the function signature and add the
widening step right after `windows` is computed:

```julia
## Splices `source_path` into `n_fragments` fragments with the given overlap
## (or gap) between consecutive fragments. `transform_pattern`:
## - :none          every fragment uses the same encode settings as the source
## - :alternate     even-indexed fragments (0-based) are recompressed/resized
##                   to simulate worst-case mismatched fidelity
## `inject_duplicate` appends one extra near-duplicate of fragment index 1
## (0-based) at the end, to create a deliberate ambiguity for the assembler.
## `rewind_frames` widens fragment 2's window backwards by that many source
## frames, so its head replays content already seen at the end of fragment
## 1 before its genuine new continuation begins, the "rewind" shape this
## project's overlap search exists to find.
function splice_fragments(source_path::String, out_dir::String;
                           n_fragments::Int, overlap_frames::Int, gap_frames::Int=0,
                           fps::Real, with_audio::Bool=true,
                           transform_pattern::Symbol=:none,
                           shuffle_order::Bool=false, strip_names::Bool=false,
                           inject_duplicate::Bool=false, rewind_frames::Int=0, seed::Int=1)
    mkpath(out_dir)
    nb_frames = probe_frame_count(source_path)
    windows = fragment_windows(nb_frames, n_fragments, overlap_frames, gap_frames)

    if rewind_frames > 0
        n_fragments < 2 && error("rewind_frames requires at least 2 fragments")
        s2, e2 = windows[2]
        s2 - rewind_frames < 0 && error("rewind_frames exceeds available source content before fragment 2")
        windows[2] = (s2 - rewind_frames, e2)
    end

    specs = FragmentSpec[]
```

(the rest of the function body, from `for (i, (s, e)) in enumerate(windows)`
onwards, is unchanged: it already derives both video and audio trims from
whatever `(s, e)` each window holds).

- [ ] **Step 4: Run the test file to verify it passes**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test; include("test/test_generator.jl")'
```

Expected: PASS, all tests in the file.

- [ ] **Step 5: Stage (do not commit)**

```bash
git add test/fixtures/generator.jl test/test_generator.jl
```

---

## Task 6: reporter.jl surfaces head_offset_frames

**Files:**
- Modify: `src/reporter.jl`
- Test: `test/test_reporter.jl`

**Interfaces:**
- Consumes: `OverlapCandidate.head_offset_frames` (Task 2).
- Produces: `report.json`'s `splices` entries always carry
  `head_offset_frames`; `report.txt`'s per-splice block gains an extra
  line only when it is non-zero.

- [ ] **Step 1: Write the failing tests**

Add one assertion to the existing `@testset "Reporter"` block in
`test/test_reporter.jl`, directly after the existing `txt = read(...)`
assertions (do not remove or change any existing assertion):

```julia
        @test !occursin("rewind", txt)
```

Then append a new top-level `@testset` after the existing one:

```julia
@testset "Reporter surfaces head_offset_frames" begin
    mktempdir() do dir
        infos = [Recension.FragmentInfo("a.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
                 Recension.FragmentInfo("b.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing)]
        rewind_cut = Recension.OverlapCandidate(1, 2, 14, 86, 201, 0.95, nothing, 0.95, nothing, false, 187)
        result = Recension.AssemblyResult([1, 2], [rewind_cut], Pair{Int, Vector{Recension.OverlapCandidate}}[], Int[])

        json_path = joinpath(dir, "report.json")
        txt_path = joinpath(dir, "report.txt")
        Recension.write_report(json_path, txt_path, infos, result, String[])

        data = JSON3.read(read(json_path, String))
        @test data.splices[1].head_offset_frames == 187
        @test data.splices[1].overlap_frames == 14

        txt = read(txt_path, String)
        @test occursin("187 frames of rewind", txt)
        @test occursin("14-frame overlap", txt)
    end
end
```

- [ ] **Step 2: Run the test to verify it fails**

```
julia --project=. -e 'using Test, JSON3; include("test/test_reporter.jl")'
```

Expected: FAIL, `data.splices[1]` has no `head_offset_frames` key, and the
`!occursin("rewind", txt)` line trivially passes but the new testset's
`occursin` checks fail.

- [ ] **Step 3: Update write_report**

In `src/reporter.jl`, update the `splices` tuple construction:

```julia
    splices = [(from = c.from, to = c.to, overlap_frames = c.overlap_frames,
                head_offset_frames = c.head_offset_frames,
                visual_confidence = c.visual_confidence, audio_confidence = c.audio_confidence,
                combined_confidence = c.combined_confidence, hint_assisted = c.hint_assisted) for c in result.cuts]
```

And update the per-splice `println` loop in the `.txt` writer:

```julia
        for c in result.cuts
            println(io, "  ", fragments[c.from].path, " -> ", fragments[c.to].path,
                    " (overlap ", c.overlap_frames, " frames, confidence ", round(c.combined_confidence; digits=2), ")")
            if c.head_offset_frames > 0
                println(io, "    fragment ", fragments[c.to].path, "'s head had ", c.head_offset_frames,
                        " frames of rewind trimmed ahead of the ", c.overlap_frames, "-frame overlap")
            end
            if c.hint_assisted
                println(io, "    resolved by filename/order hint, confidences were tied within ", HINT_TIE_MARGIN)
            end
        end
```

- [ ] **Step 4: Run the test file to verify it passes**

```
julia --project=. -e 'using Test, JSON3; include("test/test_reporter.jl")'
```

Expected: PASS, all tests in the file.

- [ ] **Step 5: Stage (do not commit)**

```bash
git add src/reporter.jl test/test_reporter.jl
```

---

## Task 7: --max-rewind CLI flag and the three-stage per-pair search

**Files:**
- Modify: `src/cli.jl`
- Modify: `README.md`
- Test: `test/test_cli.jl`

**Interfaces:**
- Consumes: `score_overlap(...; head_offsets)` (Task 2),
  `extract_boundary_frames(...; start_offset)` (Task 4),
  `splice_fragments(...; rewind_frames)` (Task 5, test-only).
- Produces: `parse_cli_args` accepts `--max-rewind` (`Float64`, default
  `90.0`). `score_all_pairs(normalised, min_confidence; window_frames=60,
  window_s=3.0, max_rewind_s=90.0)` now runs a three-stage search per pair
  and can return a candidate whose `head_offset_frames > 0`.

This is the largest task in the plan; it depends on every earlier task.

- [ ] **Step 1: Write the failing CLI-parsing test**

Append to `test/test_cli.jl`, as a new top-level `@testset` after the
existing `"CLI"` block:

```julia
@testset "CLI: --max-rewind is parsed with a sensible default" begin
    parsed = Recension.parse_cli_args(["assemble", "somedir", "-o", "out.mp4"])
    @test parsed["assemble"]["max-rewind"] == 90.0

    parsed2 = Recension.parse_cli_args(["assemble", "somedir", "-o", "out.mp4", "--max-rewind=30.0"])
    @test parsed2["assemble"]["max-rewind"] == 30.0
end
```

- [ ] **Step 2: Write the failing Stage 1 (audio-guided) orchestration test**

Append to `test/test_cli.jl` in the same new block area:

```julia
@testset "CLI: score_all_pairs finds a rewind overlap via the audio-guided Stage 1" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=10, fps=25, width=160, height=120, with_audio=true)
        frag_dir = joinpath(dir, "fragments")
        # NOTE: overlap_frames=24, not 12. Root cause, confirmed by dumping
        # score_pair's own Stage 0 call directly: at overlap_frames=12,
        # Stage 0's frame-0-only scan of these fixtures finds a
        # coincidental, non-genuine best match at h=0 whose combined
        # confidence (~0.60-0.61) clears min_confidence=0.6 on its own,
        # returning before Stage 1 ever runs. overlap_frames=24 pushes that
        # coincidental Stage 0 match cleanly below threshold (visual
        # confidence ~0.55), so Stage 1 is what actually resolves this
        # pair, which is the thing under test. Separately,
        # head_offset_frames/overlap_frames do NOT come out equal to
        # (rewind_frames, overlap_frames) themselves: splice_fragments'
        # rewind_frames widens fragment 2 by re-extracting the SAME source
        # frames already at the end of fragment 1, so the "rewind" is
        # byte-for-byte identical content, not merely similar; score_overlap's
        # own documented LENGTH_PENALTY behaviour then prefers the LONGEST
        # perfect-confidence match reachable in the search window over the
        # shorter, literal (rewind_frames, overlap_frames) split. The values
        # below are that longest-match split, hand-verified against the
        # fixture's own windows (fragment 1 = source[0,137), fragment 2
        # after rewind = source[23,250), true duplicate span [23,137) = 114
        # frames); cut_frame_to (the only field the trimmer actually
        # consumes downstream) lands at 113, one frame inside that true
        # boundary, which is the real-world-relevant correctness property
        # here. Verified deterministic across repeated runs.
        specs = splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25, with_audio=true, rewind_frames=90, seed=21)

        infos = Recension.probe_fragment.([s.path for s in specs])
        normalised = Recension.normalise_fragments(infos, joinpath(dir, "norm"))

        candidates = Recension.score_all_pairs(normalised, 0.6; max_rewind_s=10.0)
        forward = [c for c in candidates if c.from == 1 && c.to == 2]
        @test length(forward) == 1
        @test forward[1].head_offset_frames == 54
        @test forward[1].overlap_frames == 59
        @test forward[1].cut_frame_to == 113
    end
end
```

- [ ] **Step 3: Write the failing Stage 2 (visual widening fallback) orchestration test**

Same area, exercising the no-audio fallback path directly (Stage 1 is
skipped outright when either fragment lacks audio, so this isolates
Stage 2's widening loop):

```julia
@testset "CLI: score_all_pairs finds a rewind overlap via the Stage 2 widening fallback" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=10, fps=25, width=160, height=120, with_audio=false)
        frag_dir = joinpath(dir, "fragments")
        # Same overlap_frames=24 tuning and reasoning as the Stage 1 test
        # above (see its comment for the full root cause). Stage 2 here
        # converges on the same true splice boundary as Stage 1 did above
        # (cut_frame_to=113), via a different, audio-blind (window-doubling)
        # route, which is the thing under test in isolation. Verified
        # deterministic across repeated runs.
        specs = splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25, with_audio=false, rewind_frames=90, seed=23)

        infos = Recension.probe_fragment.([s.path for s in specs])
        normalised = Recension.normalise_fragments(infos, joinpath(dir, "norm"))

        candidates = Recension.score_all_pairs(normalised, 0.6; max_rewind_s=10.0)
        forward = [c for c in candidates if c.from == 1 && c.to == 2]
        @test length(forward) == 1
        @test forward[1].head_offset_frames == 53
        @test forward[1].overlap_frames == 60
        @test forward[1].cut_frame_to == 113
    end
end
```

- [ ] **Step 4: Run the tests to verify they fail**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test, JSON3; include("test/test_cli.jl")'
```

Expected: FAIL. The parsing test fails because `--max-rewind` is not a
recognised argument yet. The two orchestration tests fail because
`score_all_pairs` still only ever searches `head_offsets=[0]`, so no
`1 -> 2` candidate clears `min_confidence` at all (`forward` is empty).

- [ ] **Step 5: Add the --max-rewind CLI flag**

In `src/cli.jl`, in `parse_cli_args`, add to the `@add_arg_table! s["assemble"]` block:

```julia
        "--max-rewind"
            help = "seconds of rewind (replayed content at a fragment's head) to search for, before giving up on that pair"
            arg_type = Float64
            default = 90.0
```

- [ ] **Step 6: Thread max-rewind through main()**

In `src/cli.jl`, in `main`, change:

```julia
    candidates = score_all_pairs(normalised, opts["min-confidence"])
```

to:

```julia
    candidates = score_all_pairs(normalised, opts["min-confidence"]; max_rewind_s=opts["max-rewind"])
```

- [ ] **Step 7: Implement the three-stage score_all_pairs**

In `src/cli.jl`, replace the existing `score_all_pairs` function and add
the two new helpers right after it:

```julia
const REWIND_AUDIO_FLOOR = 0.3

## Extracts boundary hashes/audio for every fragment once, then scores every
## ordered pair whose fragments are distinct. For the "medium, but flexible"
## scale target from the spec, this stays O(n^2) pairwise comparisons over
## cheap boundary-window data rather than full-fragment decode; still the
## simplest correct approach, revisit with hash-bucket pre-filtering if it
## becomes a bottleneck in practice.
function score_all_pairs(normalised::Vector{NormalisedFragment}, min_confidence::Float64;
                          window_frames::Int=60, window_s::Float64=3.0, max_rewind_s::Float64=90.0)
    n = length(normalised)
    tails = Vector{Vector{UInt64}}(undef, n)
    heads = Vector{Vector{UInt64}}(undef, n)
    tail_audio = Vector{Vector{Float64}}(undef, n)
    head_audio = Vector{Vector{Float64}}(undef, n)

    for i in 1:n
        info = normalised[i].info
        path = normalised[i].working_path
        tails[i] = [dhash(f) for f in extract_boundary_frames(path, info, :tail, window_frames)]
        heads[i] = [dhash(f) for f in extract_boundary_frames(path, info, :head, window_frames)]
        tail_audio[i] = extract_boundary_audio(path, info, :tail, window_s)
        head_audio[i] = extract_boundary_audio(path, info, :head, window_s)
    end

    candidates = OverlapCandidate[]
    for i in 1:n, j in 1:n
        i == j && continue
        cand = score_pair(i, j, normalised, tails, heads, tail_audio, head_audio,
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

## Stage 0 (today's path, unchanged cost): head_offsets=[0] on the existing
## default-size window. Stage 1 (audio-guided), only when both fragments
## have audio: cross-correlates a wide head-audio window (sized from
## max_rewind_s) against the existing small tail-audio window to estimate
## the rewind boundary, then searches a small local video window positioned
## there. Stage 2 (expanding visual fallback): doubles the extracted head
## window up to max_rewind_s converted to frames, the only path available
## for audio-less fragments. Cheapest first; each stage only runs when the
## previous one found nothing.
function score_pair(i::Int, j::Int, normalised::Vector{NormalisedFragment},
                     tails::Vector{Vector{UInt64}}, heads::Vector{Vector{UInt64}},
                     tail_audio::Vector{Vector{Float64}}, head_audio::Vector{Vector{Float64}},
                     min_confidence::Float64, window_frames::Int, max_rewind_s::Float64)
    from_info = normalised[i].info
    to_info = normalised[j].info

    audio_hint0 = (!isempty(tail_audio[i]) && !isempty(head_audio[j])) ?
        cross_correlate_audio(tail_audio[i], head_audio[j]) : nothing
    expected_overlap_frames0 = audio_hint0 === nothing ? nothing :
        round(Int, audio_hint0.overlap_samples / BOUNDARY_AUDIO_SAMPLE_RATE * from_info.fps)

    stage0 = score_overlap(i, j, tails[i], from_info.frame_count, heads[j];
                            audio_hint=audio_hint0, min_confidence=min_confidence,
                            expected_overlap_frames=expected_overlap_frames0)
    stage0 !== nothing && return stage0

    if from_info.has_audio && to_info.has_audio
        wide_head_audio = extract_boundary_audio(normalised[j].working_path, to_info, :head, max_rewind_s)
        wide_hint = cross_correlate_audio(tail_audio[i], wide_head_audio)
        if wide_hint.score >= REWIND_AUDIO_FLOOR
            estimated_offset = round(Int, wide_hint.overlap_samples / BOUNDARY_AUDIO_SAMPLE_RATE * to_info.fps)
            # A local window with window_frames of margin on either side of
            # the coarse audio estimate, to absorb realistic estimation
            # error without needing to widen further.
            local_start = max(0, estimated_offset - window_frames)
            local_heads = [dhash(f) for f in extract_boundary_frames(normalised[j].working_path, to_info, :head,
                                                                       2 * window_frames; start_offset=local_start)]
            stage1 = score_overlap(i, j, tails[i], from_info.frame_count, local_heads;
                                    audio_hint=wide_hint, min_confidence=min_confidence,
                                    head_offsets=0:max(0, length(local_heads) - 1))
            stage1 !== nothing && return shift_head_offset(stage1, local_start)
        end
    end

    # Stage 2 is skipped outright when both fragments have audio: Stage 1's
    # wide cross-correlation has, in that case, already scanned virtually
    # the whole candidate range and found no acceptable correlation (or it
    # would have returned above), which is strong negative evidence that no
    # genuine overlap exists anywhere between this pair. Proceeding to a
    # blind, audio-unconfirmed visual widening search regardless was found,
    # empirically, to be far too permissive on this project's own low-
    # resolution synthetic test fixtures: a handful of repeating ffmpeg test
    # patterns (see generator.jl) give a coarse dHash comparison enough
    # incidental self-similarity that an unconstrained (h, k) search across
    # a fragment's entire length routinely turns up a coincidental match
    # clearing min_confidence for pairs with no genuine shared content at
    # all, corrupting assembly order across several pre-existing regression
    # fixtures. Restricting Stage 2 to audio-less pairs matches its own
    # documented purpose above ("the only path available for audio-less
    # fragments") exactly, and removes every one of those false positives
    # without weakening Stage 0/1 at all.
    if !(from_info.has_audio && to_info.has_audio)
        max_rewind_frames = round(Int, max_rewind_s * to_info.fps)
        window_size = window_frames
        while true
            capped_size = min(window_size, max_rewind_frames)
            wide_heads = [dhash(f) for f in extract_boundary_frames(normalised[j].working_path, to_info, :head, capped_size)]
            stage2 = score_overlap(i, j, tails[i], from_info.frame_count, wide_heads;
                                    min_confidence=min_confidence, head_offsets=0:max(0, length(wide_heads) - 1))
            stage2 !== nothing && return stage2
            capped_size >= max_rewind_frames && break
            window_size *= 2
        end
    end

    return nothing
end
```

**Known deviation from the design spec, accepted by the user (2026-08-02):**
the design spec's Stage 2 text ("when audio is missing, weak, or stage 1
still found nothing") implies Stage 2 should run as a fallback even when
both fragments have audio but Stage 1's estimate isn't confident enough.
Implementing that literally reintroduced a real, reproducible regression:
Stage 2's unconstrained `(h, k)` search, run for every ordered pair the
earlier stages didn't resolve (most pairs in a real fragment set, since
only true chain edges are genuine matches), found spurious matches between
genuinely unrelated fragments in this project's own low-diversity synthetic
test fixtures, corrupting five pre-existing tests' assembly order. This was
confirmed not to be a fixture-tuning issue (sweeping `duration_s` made the
spurious confidence worse, not better). The accepted fix, above, skips
Stage 2 whenever both fragments have audio, on the reasoning that Stage 1
having already scanned virtually the whole candidate range and found
nothing is itself strong negative evidence. Net effect, documented in
`README.md`: Stage 2's visual widening fallback currently only serves
audio-less pairs; an audio-having pair whose true rewind has a weak or
noisy audio signal will not currently get a visual-only fallback. Revisit
with a more targeted fix (e.g. a minimum-overlap-length or corroboration
floor specific to uncorroborated Stage 2 matches) as separate follow-up
work if this narrower guarantee proves to matter in practice.

**Follow-up (2026-08-03): the blanket gate above was replaced with a
targeted corroboration bar, after real-world (non-synthetic) footage showed
the narrower guarantee above genuinely mattered.** Real film footage
surfaced pairs with strong, genuine visual matches (confidence 0.918 at
k=37 frames, and 0.958 at k=62 frames) that Stage 2 would have found, but
never got the chance to: both fragments had audio, and Stage 1's audio
correlation at those specific reel-swap points was not merely weak but
essentially uncorrelated noise (one estimate landed ~4700 frames from the
true match). `src/cli.jl` now removes the `if !(from_info.has_audio &&
to_info.has_audio)` gate entirely - Stage 2 runs for every pair Stage 0/1
left unresolved, audio or not - and instead gates acceptance of Stage 2's
own candidate, since a Stage 2 candidate is always uncorroborated (it never
carries an `audio_hint`). The original single-constant design sketched
above (a bare minimum-overlap-length) was tried first and found
insufficient under the same empirical rigor as the original investigation:
dumping `score_all_pairs`' raw candidates directly (before any new floor
existed) across the five fixtures that regressed under a fully unconditional
Stage 2 showed TWO distinct shapes of coincidental match in this project's
low-diversity synthetic fixtures, only one of which a length floor can ever
exclude:
- short-but-near-perfect (k as low as 6-11 frames at confidence up to
  ~0.996) - exactly what a length floor targets, and LENGTH_PENALTY
  (overlap_scorer.jl) barely discourages on its own;
- long-but-middling (k reaching 60, the hard ceiling - `tails[i]` is always
  exactly `window_frames`=60 hashes, so no Stage 2 candidate can ever
  exceed that - at confidence only ~0.81-0.87), arising because widening
  Stage 2's head window purely grows the (h, k) search space searched from
  the same frame-0 start, and over enough (h, k) cells this project's
  low-diversity fixtures reliably turn up an increasingly long coincidental
  run. This shape defeats ANY length floor at or below the ceiling, since it
  reaches the ceiling itself; it was confirmed to still corrupt the
  "flagged ambiguity from injected near-duplicate" tests (with and without
  `--hints`) at every length-floor value tried between the shortest
  observed short-shape match and the k<=60 ceiling.

The two shapes are separated by CONFIDENCE, not length (the long-shape
match's ~0.81-0.87 sits comfortably below the real-world genuine matches'
0.918/0.958), so the accepted fix uses two constants together, both
gating acceptance of every Stage 2 candidate via a small `stage2_acceptable`
predicate: `STAGE2_MIN_OVERLAP_FRAMES = 25` (rejects the short-shape
coincidences; comfortably below the real-world k=37/62) and
`STAGE2_CONFIDENCE_FLOOR = 0.88` (rejects the long-shape coincidences;
comfortably between the observed ~0.81-0.87 spurious ceiling and the
real-world 0.918/0.958). A candidate failing either floor is rejected
exactly as one failing `min_confidence` is: Stage 2's widening loop keeps
trying larger window sizes (if any remain) rather than accepting it. This
was validated against the full test suite, not just the originally-named
five: all five original regressions stay fixed, the pre-existing
"flagged ambiguity from injected near-duplicate" tests (not among the
original five, but broken by a plain length-only floor as described above)
remain green, and the original audio-less Stage 2 fixture (genuine
overlap_frames=60 at confidence ~0.999) still clears both floors
comfortably. See `STAGE2_MIN_OVERLAP_FRAMES`'s own comment in `src/cli.jl`
for the full empirical derivation.

- [ ] **Step 8: Document --max-rewind in the README**

In `README.md`, in the Options list, add a new bullet after the
`--hints` entry:

```markdown
- `--max-rewind=N` (default `90.0`, seconds): the ceiling on how much
  rewind (replayed content at a fragment's head, before its genuine new
  continuation begins) Recension will search for on a pair whose true
  overlap is not at the head's very first frame. Pairs whose true splice
  is at frame 0, the common case, cost nothing extra regardless of this
  setting.
```

- [ ] **Step 9: Run the full test file to verify everything passes**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test, JSON3; include("test/test_cli.jl")'
```

Expected: PASS, including every pre-existing assertion in the file. If the
Stage 1 or Stage 2 orchestration tests do not converge reliably (flaky
across runs), consider adjusting `REWIND_AUDIO_FLOOR`, the local window
margin in Stage 1, or the fixture's `duration_s`/`rewind_frames`, following
this project's established practice of empirically tuning fixture
parameters against real ffmpeg output (see the `duration_s=16` comment in
`test/test_integration.jl` for precedent).

- [ ] **Step 10: Stage (do not commit)**

```bash
git add src/cli.jl README.md test/test_cli.jl
```

---

## Task 8: End-to-end integration tests and full suite regression

**Files:**
- Modify: `test/test_integration.jl`

**Interfaces:**
- Consumes: everything from Tasks 1-7.
- Produces: no new production interfaces; confirms the whole pipeline
  (fixture with a rewind block through `Recension.main` to `report.json`)
  matches ground truth, and that exceeding `--max-rewind` degrades to
  today's orphan handling rather than a wrong splice or a crash.

- [ ] **Step 1: Write the end-to-end rewind-recovery test**

Append to `test/test_integration.jl`:

```julia
@testset "Integration: rewind-offset splice recovered end to end" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=10, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        # overlap_frames=24, not 12: Task 7 found that at overlap_frames=12,
        # Stage 0's frame-0-only scan of these fixtures finds a
        # coincidental, non-genuine match that clears min_confidence on its
        # own, before Stage 1/2 ever run, for this exact
        # duration_s=10/n_fragments=2 geometry. overlap_frames=24 avoids
        # that. This fixture is geometrically identical to Task 7's own
        # Stage 1 orchestration test (same duration_s, n_fragments,
        # overlap_frames, rewind_frames, fps, with_audio; only the seed
        # differs, which does not affect content since strip_names and
        # shuffle_order are both false here), so head_offset_frames=54,
        # overlap_frames=59 below are expected to reproduce exactly - verify
        # this directly rather than trusting it blindly, since it is a
        # prediction from a different test, not a re-derivation for this one.
        specs = splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25,
                                  with_audio=true, rewind_frames=90, seed=13)

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out, "--max-rewind=10.0"])
        @test exit_code == 0

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        path_to_original = Dict(s.path => s.original_index for s in specs)
        recovered_original_order = [path_to_original[report.fragments[i]] for i in report.order]
        @test recovered_original_order == 1:2

        @test length(report.splices) == 1
        @test report.splices[1].head_offset_frames == 54
        @test report.splices[1].overlap_frames == 59
    end
end
```

- [ ] **Step 2: Write the exceeded-cap test**

Append to `test/test_integration.jl`:

```julia
@testset "Integration: rewind exceeding --max-rewind is not found, fragment orphaned not crashed" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=14, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        # overlap_frames=24, not 12, for the same reason as the previous
        # test: avoids a coincidental Stage 0 match on this fixture shape
        # that could otherwise falsely "resolve" the 1 -> 2 pair Stage 0
        # was never meant to solve in this test.
        specs = splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=24, fps=25,
                                  with_audio=true, rewind_frames=90, seed=17)

        out = joinpath(dir, "out.mp4")
        # A --max-rewind cap (1s = 25 frames) well below the true 90-frame
        # (3.6s) rewind on fragment 2's head means the 1 -> 2 edge is never
        # discovered; today's orphan handling applies to fragment 1, and the
        # unaffected 2 -> 3 edge still assembles cleanly, rather than a
        # wrong splice or a crash.
        exit_code = Recension.main(["assemble", frag_dir, "-o", out, "--max-rewind=1.0"])
        @test exit_code == 2
        @test isfile(out)

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        path_to_original = Dict(s.path => s.original_index for s in specs)
        @test length(report.order) == 2
        recovered_original_order = [path_to_original[report.fragments[i]] for i in report.order]
        @test recovered_original_order == [2, 3]
        @test path_to_original[report.fragments[report.orphans[1]]] == 1
    end
end
```

- [ ] **Step 3: Run the new tests to verify they fail**

```
julia --project=. -e 'include("test/fixtures/generator.jl"); using .Fixtures; using Test, JSON3; include("test/test_integration.jl")'
```

Expected: FAIL (or error) before Tasks 1-7 are applied. If this task is
being executed after Tasks 1-7 are already staged, both new tests
should already PASS on the first run; if so, skip straight to Step 4.

- [ ] **Step 4: Run the full test suite**

```
julia --project=. -e 'using Pkg; Pkg.test()'
```

Expected: PASS, every testset in `test/runtests.jl`, with no fixture
using `rewind_frames` anywhere outside this task's and Task 5's and
Task 7's own new tests, confirming the change is additive to every
pre-existing scenario (happy path, ambiguity, orphan, multi-chain, hints,
normalise=preserve, and so on).

- [ ] **Step 5: Stage (do not commit)**

```bash
git add test/test_integration.jl
```

---

## After this plan

Run the large-change review cycle (`/shipcheck`): green the gates again
(the full suite from Task 8 Step 4 already covers this), run `bin/recension`
for real against a small rewind fixture, then `/code-review` and
`/simplify`.
