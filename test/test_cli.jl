using Test
using Recension
using JSON3

@testset "CLI" begin
    @testset "invalid --normalise value is rejected" begin
        mktempdir() do dir
            src = joinpath(dir, "source.mp4")
            generate_source_clip(src; duration_s=4, fps=25, width=160, height=120, with_audio=false)
            frag_dir = joinpath(dir, "fragments")
            splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=10, fps=25, with_audio=false)
            out = joinpath(dir, "out.mp4")
            @test_throws ErrorException Recension.main(["assemble", frag_dir, "-o", out, "--normalise=bogus"])
        end
    end

    @testset "--min-confidence genuinely constrains the search" begin
        mktempdir() do dir
            src = joinpath(dir, "source.mp4")
            generate_source_clip(src; duration_s=6, fps=25, width=160, height=120, with_audio=true)
            frag_dir = joinpath(dir, "fragments")
            splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=12, fps=25, with_audio=true, seed=2)
            out = joinpath(dir, "out.mp4")

            # An unreachable confidence threshold means no candidate edge can
            # ever be accepted, so assembly must fail outright - direct
            # evidence that `--min-confidence` genuinely threads through to
            # `score_overlap` rather than being parsed and ignored.
            @test_throws Recension.NoOverlapFoundError Recension.main(["assemble", frag_dir, "-o", out, "--min-confidence=1.01"])

            # The same fixture at the default threshold assembles cleanly.
            exit_code = Recension.main(["assemble", frag_dir, "-o", out, "--min-confidence=0.6"])
            @test exit_code == 0
            @test isfile(out)
        end
    end

    @testset "--normalise=preserve completes and is honoured" begin
        mktempdir() do dir
            matching = [joinpath(dir, "m1.mp4"), joinpath(dir, "m2.mp4")]
            for p in matching
                generate_source_clip(p; duration_s=3, fps=25, width=160, height=120, with_audio=false)
            end
            mismatched_path = joinpath(dir, "m3.mp4")
            run(`ffmpeg -y -loglevel error -f lavfi -i testsrc2=size=320x240:rate=30:duration=3 -c:v libx264 -pix_fmt yuv420p $mismatched_path`)

            frag_dir = joinpath(dir, "fragments")
            mkpath(frag_dir)
            for p in vcat(matching, [mismatched_path])
                cp(p, joinpath(frag_dir, basename(p)))
            end

            out = joinpath(dir, "out.mp4")
            Recension.main(["assemble", frag_dir, "-o", out, "--normalise=preserve", "--min-confidence=0.0"])
            @test isfile(out)

            report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
            # The mismatched-resolution fragment genuinely needed resampling
            # for matching, so `normalisation_notes` (Fix 3) must be
            # non-empty - direct evidence that --normalise=preserve was
            # accepted and ran the normalisation path, rather than being
            # ignored.
            @test !isempty(report.normalisation_notes)
        end
    end

    @testset "progress output reports each pipeline stage" begin
        mktempdir() do dir
            src = joinpath(dir, "source.mp4")
            generate_source_clip(src; duration_s=4, fps=25, width=160, height=120, with_audio=true)
            frag_dir = joinpath(dir, "fragments")
            splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=10, fps=25, with_audio=true)
            out = joinpath(dir, "out.mp4")

            captured = mktemp() do path, io
                redirect_stderr(io) do
                    Recension.main(["assemble", frag_dir, "-o", out])
                end
                close(io)
                read(path, String)
            end

            @test occursin("Probing", captured)
            @test occursin("Normalising", captured)
            @test occursin("Scoring", captured)
            @test occursin("graph", captured)
            @test occursin("Assembling", captured)
            @test occursin("render", captured)
            @test occursin("report", captured)
        end
    end

    @testset "--hints=filename threads through to a clean assembly" begin
        mktempdir() do dir
            src = joinpath(dir, "source.mp4")
            generate_source_clip(src; duration_s=8, fps=25, width=160, height=120, with_audio=true)
            frag_dir = joinpath(dir, "fragments")
            splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=12, fps=25, with_audio=true)
            out = joinpath(dir, "out.mp4")

            exit_code = Recension.main(["assemble", frag_dir, "-o", out, "--hints=filename"])
            @test exit_code == 0
            @test isfile(out)
        end
    end

    @testset "--hints pointing at a missing file errors out" begin
        mktempdir() do dir
            src = joinpath(dir, "source.mp4")
            generate_source_clip(src; duration_s=6, fps=25, width=160, height=120, with_audio=true)
            frag_dir = joinpath(dir, "fragments")
            splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=10, fps=25, with_audio=true)
            out = joinpath(dir, "out.mp4")

            @test_throws ErrorException Recension.main(["assemble", frag_dir, "-o", out, "--hints=$(joinpath(dir, "nope.txt"))"])
        end
    end
end

@testset "CLI: --max-rewind is parsed with a sensible default" begin
    parsed = Recension.parse_cli_args(["assemble", "somedir", "-o", "out.mp4"])
    @test parsed["assemble"]["max-rewind"] == 90.0

    parsed2 = Recension.parse_cli_args(["assemble", "somedir", "-o", "out.mp4", "--max-rewind=30.0"])
    @test parsed2["assemble"]["max-rewind"] == 30.0
end

@testset "CLI: score_all_pairs finds a rewind overlap via the audio-guided Stage 1" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=10, fps=25, width=160, height=120, with_audio=true)
        frag_dir = joinpath(dir, "fragments")
        # NOTE: overlap_frames=24, not the 12 the plan's brief specified.
        # Root cause, confirmed by dumping score_pair's own Stage 0 call
        # directly: at overlap_frames=12, Stage 0's frame-0-only scan of
        # these fixtures (dhash on 160x120 synthetic test patterns) finds a
        # coincidental, non-genuine best match at h=0 whose combined
        # confidence (~0.60-0.61) clears min_confidence=0.6 on its own, an
        # unrelated near-tie that returns before Stage 1 ever runs at all.
        # overlap_frames=24 pushes that coincidental Stage 0 match cleanly
        # below threshold (visual confidence ~0.55), so Stage 1 is what
        # actually resolves this pair, which is the thing under test.
        # Separately, head_offset_frames/overlap_frames do NOT come out
        # equal to (rewind_frames, overlap_frames) themselves: splice_fragments'
        # rewind_frames widens fragment 2 by re-extracting the SAME source
        # frames already at the end of fragment 1, so the "rewind" is
        # byte-for-byte identical content, not merely similar. score_overlap's
        # own documented behaviour (see LENGTH_PENALTY in overlap_scorer.jl)
        # then prefers the LONGEST perfect-confidence match reachable in the
        # search window over the shorter, literal (rewind_frames,
        # overlap_frames) split, since both are genuine matches and the
        # longer one is not length-penalised as much. head_offset_frames and
        # overlap_frames below are this longest-match split, hand-verified
        # against the fixture's own windows (fragment 1 = source[0,137),
        # fragment 2 after rewind = source[23,250), true duplicate span
        # [23,137) = 114 frames); cut_frame_to (the only field the trimmer
        # actually consumes downstream, see trimmer.jl) lands at 113, one
        # frame inside that true boundary, which is the real-world-relevant
        # correctness property here. Verified deterministic (single-threaded
        # libx264, see generator.jl) across repeated runs.
        specs = splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25, with_audio=true, rewind_frames=90, seed=21)

        infos = Recension.probe_fragment.([s.path for s in specs])
        normalised = Recension.normalise_fragments(infos, joinpath(dir, "norm"))

        candidates = Recension.score_all_pairs(normalised, 0.6; max_rewind_s=10.0)
        forward = [c for c in candidates if c.from == 1 && c.to == 2]
        @test length(forward) == 1
        # 56/57 with the fixture font pinned (generator.jl FIXTURE_FONT; the old
        # 54/59 came from fontconfig's default font on one machine)
        @test forward[1].head_offset_frames == 56
        @test forward[1].overlap_frames == 57
        @test forward[1].cut_frame_to == 113
    end
end

@testset "CLI: Stage 1's local video search never returns a splice beyond --max-rewind" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=10, fps=25, width=160, height=120, with_audio=true)
        frag_dir = joinpath(dir, "fragments")
        # Same fixture as the Stage 1 orchestration test above (same
        # duration_s/n_fragments/overlap_frames/rewind_frames/seed), which
        # established that this pair's genuine duplicate reaches
        # cut_frame_to=113 frames (4.52s) at a generous max_rewind_s=10.0.
        # Here max_rewind_s=3.0 (75 frames) is deliberately smaller than
        # that, but still large enough for Stage 1's wide-audio floor gate
        # to pass (confirmed by direct instrumentation: raw wide_hint.score
        # ~0.457 at this max_rewind_s, comfortably above REWIND_AUDIO_FLOOR
        # after rescaling) - unlike the "exceeding --max-rewind" integration
        # test in test_integration.jl, where a much smaller max_rewind_s=1.0
        # fails the audio floor outright before Stage 1's local video search
        # even runs. This test's whole point is the OPPOSITE case: the floor
        # passes, Stage 1's local video search does run, and what is under
        # test is whether that search's own window is kept from reaching
        # past max_rewind_frames. Directly replaying Stage 1's pre-fix logic
        # (no clamp on local_start or the local window's size) against this
        # exact fixture confirmed it used to return cut_frame_to=113 - 38
        # frames past the 75-frame cap - which is precisely the bug Finding
        # 2 fixes. With the fix, the search is confined to frames [15, 75)
        # of fragment 2's head: the true alignment for these tail frames
        # actually sits at head frames [78, 114), outside that range, so
        # what the confined search lands on (h=39, k=36) is NOT a genuine
        # sub-span of the true duplicate, it is a different, weaker
        # coincidental match (combined confidence ~0.646, only just above
        # min_confidence=0.6) that happens to clear the bar within the
        # capped range. That is the correct, intended behaviour of a hard
        # cap: cut_frame_to lands at exactly the cap (never beyond it), not
        # at the true splice point, which is the property under test here,
        # not evidence of a "valid shorter match". Verified deterministic
        # across repeated runs.
        specs = splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25, with_audio=true, rewind_frames=90, seed=21)

        infos = Recension.probe_fragment.([s.path for s in specs])
        normalised = Recension.normalise_fragments(infos, joinpath(dir, "norm"))

        candidates = Recension.score_all_pairs(normalised, 0.6; max_rewind_s=3.0)
        forward = [c for c in candidates if c.from == 1 && c.to == 2]
        @test length(forward) == 1
        max_rewind_frames = round(Int, 3.0 * 25)
        @test forward[1].head_offset_frames == 39
        @test forward[1].overlap_frames == 36
        @test forward[1].cut_frame_to == max_rewind_frames  # == 75, never beyond it
        @test forward[1].head_offset_frames <= max_rewind_frames
    end
end

@testset "CLI: stage2_acceptable rejects a short uncorroborated match on length alone, accepts a longer genuine one" begin
    # Direct, hash-free exercise of score_pair's Stage 2 acceptance gate
    # (STAGE2_MIN_OVERLAP_FRAMES/STAGE2_CONFIDENCE_FLOOR via
    # stage2_acceptable), rather than a full fixture: this is the exact
    # mechanism under test, and hand-built OverlapCandidate values pin its
    # two boundaries precisely and deterministically, which a video fixture
    # cannot do reliably (see the empirical investigation behind the two
    # constants' own comment in cli.jl - reproducing BOTH failure shapes,
    # short-and-near-perfect and long-and-middling, in a single ffmpeg-based
    # fixture on demand is not something this project's low-diversity
    # generators offer a stable knob for).
    #
    # Case 1: a short (below STAGE2_MIN_OVERLAP_FRAMES), near-perfect
    # match, the "coincidentally bit-perfect short match" LENGTH_PENALTY
    # only lightly discourages (see overlap_scorer.jl) - exactly the shape
    # this project's own regression suite turned up (e.g. a 7-frame match
    # at 0.996 confidence between genuinely unrelated fragments). Rejected
    # on length alone, despite comfortably clearing STAGE2_CONFIDENCE_FLOOR.
    short_spurious = Recension.OverlapCandidate(1, 2, Recension.STAGE2_MIN_OVERLAP_FRAMES - 1, 100,
                                                 Recension.STAGE2_MIN_OVERLAP_FRAMES - 1, 0.999, nothing, 0.999)
    @test !Recension.stage2_acceptable(short_spurious)

    # Case 2: a long (at the ceiling Stage 2 can ever report - see the
    # constants' own comment) but only middling-confidence match - the
    # OTHER shape the regression suite turned up, reachable purely by
    # widening Stage 2's search space over enough (h, k) cells in this
    # project's low-diversity fixtures. Rejected on confidence alone,
    # despite comfortably clearing STAGE2_MIN_OVERLAP_FRAMES.
    long_middling = Recension.OverlapCandidate(1, 2, 60, 100, 60, 0.85, nothing, 0.85)
    @test !Recension.stage2_acceptable(long_middling)

    # Case 3: a longer genuine match clearing BOTH floors comfortably (the
    # real-world motivating shape: k=37-62 frames at 0.918-0.958
    # confidence) - accepted.
    longer_genuine = Recension.OverlapCandidate(1, 2, 40, 100, 40, 0.95, nothing, 0.95)
    @test Recension.stage2_acceptable(longer_genuine)

    # Both floors are inclusive (>=): sitting exactly on either boundary
    # still accepts, not just comfortably above it.
    on_both_boundaries = Recension.OverlapCandidate(1, 2, Recension.STAGE2_MIN_OVERLAP_FRAMES, 100,
                                                     Recension.STAGE2_MIN_OVERLAP_FRAMES,
                                                     Recension.STAGE2_CONFIDENCE_FLOOR, nothing,
                                                     Recension.STAGE2_CONFIDENCE_FLOOR)
    @test Recension.stage2_acceptable(on_both_boundaries)
end

@testset "CLI: score_all_pairs finds a rewind overlap via the Stage 2 widening fallback" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=10, fps=25, width=160, height=120, with_audio=false)
        frag_dir = joinpath(dir, "fragments")
        # Same overlap_frames=24 tuning and same reasoning as the Stage 1
        # test above (see its comment for the full root cause): without
        # audio to gate it, Stage 0's own coincidental match must be pushed
        # below min_confidence some other way, and overlap_frames=24 does
        # that here too. Stage 2 here converges on the same true splice
        # boundary as Stage 1 did above (cut_frame_to=113, one frame inside
        # the fixture's true 114-frame duplicate span), via a different,
        # audio-blind (window-doubling) route, which is the thing under
        # test in isolation. Verified deterministic across repeated runs.
        specs = splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25, with_audio=false, rewind_frames=90, seed=23)

        infos = Recension.probe_fragment.([s.path for s in specs])
        normalised = Recension.normalise_fragments(infos, joinpath(dir, "norm"))

        candidates = Recension.score_all_pairs(normalised, 0.6; max_rewind_s=10.0)
        forward = [c for c in candidates if c.from == 1 && c.to == 2]
        @test length(forward) == 1
        # 56/57 with the fixture font pinned (generator.jl FIXTURE_FONT; the old
        # 53/60 came from fontconfig's default font on one machine)
        @test forward[1].head_offset_frames == 56
        @test forward[1].overlap_frames == 57
        @test forward[1].cut_frame_to == 113
    end
end

@testset "CLI: output audio follows the assembled chain, not the first file by name" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=8, fps=25, width=160, height=120, with_audio=true)
        frag_dir = joinpath(dir, "fragments")
        splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=24, fps=25, with_audio=true, seed=31)
        # An unrelated, silent clip that sorts first by name and ends up an
        # orphan: it must not decide whether the output carries audio.
        orphan = joinpath(frag_dir, "a_orphan.mp4")
        run(`ffmpeg -y -loglevel error -f lavfi -i mandelbrot=size=160x120:rate=25 -frames:v 100 -c:v libx264 -threads 1 -pix_fmt yuv420p $orphan`)

        out = joinpath(dir, "out.mp4")
        Recension.main(["assemble", frag_dir, "-o", out])
        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        orphan_idx = findfirst(==(orphan), collect(String, report.fragments))
        @test orphan_idx !== nothing && !(orphan_idx in report.order)
        @test Recension.probe_fragment(out).has_audio == true
    end
end
