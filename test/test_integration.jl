using Test
using Recension
using JSON3

@testset "Integration: happy path" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=8, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        specs = splice_fragments(src, frag_dir; n_fragments=4, overlap_frames=15, fps=25,
                                  with_audio=true, transform_pattern=:alternate,
                                  shuffle_order=true, strip_names=true, seed=3)

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out])
        @test exit_code == 0  # clean assembly: no orphans, no ambiguities

        @test isfile(out)
        report_path = joinpath(dirname(out), "report.json")
        @test isfile(report_path)
        report = JSON3.read(read(report_path, String))

        # the recovered order, read back through fragment paths, matches the
        # ground-truth original_index order regardless of shuffle
        path_to_original = Dict(s.path => s.original_index for s in specs)
        recovered_original_order = [path_to_original[report.fragments[i]] for i in report.order]
        @test recovered_original_order == 1:4
        @test isempty(report.orphans)

        out_info = Recension.probe_fragment(out)
        expected_frames = sum(s.end_frame - s.start_frame for s in specs) - 15 * 3  # minus the 3 overlaps
        @test isapprox(out_info.frame_count, expected_frames; atol=2)
    end
end

@testset "Integration: flagged ambiguity from injected near-duplicate" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        # NOTE: duration_s=16, not the 8 the plan's brief specified (nor the
        # 10 an earlier fix round settled on, see task-15-report.md - that
        # value later regressed under a routine ffmpeg point upgrade, see
        # below). Root cause, confirmed by dumping score_all_pairs candidates
        # directly: extract_boundary_audio (src/boundary_extractor.jl) clamps
        # its window to `min(window_s, info.duration_s)`, and the default
        # window_s is 3.0. At duration_s=10 with n_fragments=4, each fragment
        # is only ~2.96s long, i.e. SHORTER than the 3.0s audio window, so the
        # "tail" and "head" audio windows both collapse to nearly the entire
        # fragment. The injected duplicate (a re-encoded copy of fragment 2)
        # then cross-correlates its own near-whole-fragment audio against
        # fragment 2's own near-whole-fragment audio and gets a near-perfect
        # score (~0.996) - not because it is genuinely adjacent, but because
        # at this fragment length "tail vs head" is barely distinguishable
        # from "whole clip vs whole clip". That artificial inflation is what
        # let the duplicate's edge outscore the genuine adjacent-fragment edge
        # into the same node; it depends on exact encoder output landing on
        # one side of a knife-edge margin, which is why a prior ffmpeg point
        # upgrade alone was enough to flip it back. At duration_s=16 each
        # fragment is ~4.48s, comfortably longer than the 3.0s window (a
        # ~1.5s margin), so the boundary windows only ever compare genuine
        # boundary regions; the duplicate's audio confidence drops to ~0.51-0.72
        # and the real, longer-overlap edges win outright. Verified
        # deterministic (single-threaded libx264, see generator.jl) across
        # repeated runs.
        generate_source_clip(src; duration_s=16, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        specs = splice_fragments(src, frag_dir; n_fragments=4, overlap_frames=15, fps=25,
                                  with_audio=true, inject_duplicate=true, seed=5)

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out])
        @test exit_code == 2  # succeeded, but flagged an ambiguity

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        @test !isempty(report.ambiguities)
    end
end

@testset "Integration: unrelated fragment reported as orphan" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=6, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        specs = splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=12, fps=25, with_audio=true)

        # An unrelated clip (different test pattern) dropped into the same
        # directory. NOTE: the plan's brief used smptebars for this, but
        # generate_source_clip's own segments (as rewritten during Task 14's
        # fix rounds) already include a real smptebars segment, and smptebars
        # is a static, non-animating pattern - so an independently generated
        # smptebars clip is pixel-identical to part of the genuine source,
        # not unrelated to it at all, and was observed to splice itself
        # straight into the recovered chain. cellauto (with a fixed
        # random_seed for determinism) shares no content with any of the
        # source's four generators, and giving it its own unrelated audio
        # track means any candidate edge touching it is rejected outright by
        # the audio-floor veto in score_overlap, rather than merely scoring
        # low on visual confidence alone - this was verified to be robust
        # across repeated runs, where the smptebars original was not (see
        # task-15-report.md).
        unrelated_src = joinpath(dir, "unrelated_source.mp4")
        run(`ffmpeg -y -loglevel error -f lavfi -i "cellauto=size=160x120:rate=25:random_seed=42" -f lavfi -i "sine=frequency=300:duration=2" -frames:v 50 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest $unrelated_src`)
        cp(unrelated_src, joinpath(frag_dir, "unrelated.mp4"))

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out])
        @test exit_code == 2  # succeeded, but flagged an orphan

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        @test any(p -> occursin("unrelated", p), [report.fragments[i] for i in report.orphans])
    end
end

@testset "Integration: multiple genuine chains; the longest wins and the rest orphan" begin
    mktempdir() do dir
        # This scenario replaces an earlier "gap" scenario that, on review,
        # mechanistically duplicated the orphan scenario above (a single
        # disconnected node excluded by the AUDIO_FLOOR veto) rather than
        # exercising the behaviourally distinct logic at assembler.jl:77,
        # `longest = chains[argmax(length.(chains))]`: when the candidate
        # graph resolves into more than one genuine chain, only the longest
        # is kept as `order` and every fragment belonging to a shorter chain
        # is orphaned, not silently dropped and not fabricated into the main
        # chain. That requires TWO independently-splicable chains of
        # different lengths, not one chain plus a single isolated fragment.
        #
        # Getting genuinely unrelated content for the two chains needed its
        # own investigation. The obvious first idea - call generate_source_clip
        # twice with different duration_s values - was tried and rejected
        # empirically before committing to this construction: generate_source_clip
        # always concatenates its same four fixed generators (testsrc2,
        # smptebars, rgbtestsrc, gradients) starting each one from frame zero
        # regardless of duration_s, so two calls with different durations
        # produce segments that are identical prefixes of each other for the
        # same generator, not unrelated content - exactly the kind of
        # content collision task-15-report.md already documents for a single
        # static smptebars segment. Reusing generate_source_clip for a second
        # chain would silently reintroduce that same bug.
        #
        # Instead, chain B is built from two generators that do not appear
        # anywhere in generate_source_clip's set (mandelbrot, life), with a
        # fixed random_seed on `life` (its default is -1, i.e. reseed from
        # wall-clock time, which would make the fixture non-deterministic),
        # plus its own distinct audio waveform (a fixed-frequency sine,
        # rather than generate_source_clip's sin(1000*t*t) chirp) so the
        # AUDIO_FLOOR veto in score_overlap rejects any spurious cross-chain
        # candidate outright, the same technique already validated for the
        # orphan scenario above.
        #
        # This was verified empirically, not assumed: score_all_pairs was
        # called directly at min_confidence=0.0 against the combined
        # five-fragment directory below, across three separate runs. Every
        # run found exactly 6 candidates (the true edges/reverse-edges within
        # each chain) and zero candidates crossing between chain A and chain
        # B fragments - e.g.
        #   chainA_001 -> chainA_002  combined=0.836   chainB_001 -> chainB_002  combined=0.978
        #   chainA_002 -> chainA_003  combined=0.841   chainB_002 -> chainB_001  combined=0.654
        #   (plus the two within-chain reverse edges, both losing candidates)
        # with no chainA<->chainB edge appearing at any confidence level.

        # Chain A: the longer chain (3 fragments), built the normal way.
        src_a = joinpath(dir, "source_a.mp4")
        generate_source_clip(src_a; duration_s=8, fps=25, width=160, height=120, with_audio=true)
        tmpA = joinpath(dir, "chainA_raw")
        specs_a = splice_fragments(src_a, tmpA; n_fragments=3, overlap_frames=15, fps=25, with_audio=true, seed=7)

        # Chain B: the shorter chain (2 fragments), built from a source with
        # no content or audio in common with chain A (see investigation note
        # above).
        src_b = joinpath(dir, "source_b.mp4")
        mktempdir() do srcdir
            seg1 = joinpath(srcdir, "seg1.mp4")
            run(`ffmpeg -y -loglevel error -f lavfi -i mandelbrot=size=160x120:rate=25 -frames:v 50 -c:v libx264 -pix_fmt yuv420p $seg1`)
            seg2 = joinpath(srcdir, "seg2.mp4")
            run(`ffmpeg -y -loglevel error -f lavfi -i "life=size=160x120:rate=25:mold=10:ratio=0.4:random_seed=42" -frames:v 50 -c:v libx264 -pix_fmt yuv420p $seg2`)
            list_path = joinpath(srcdir, "list.txt")
            open(list_path, "w") do io
                println(io, "file '$(seg1)'")
                println(io, "file '$(seg2)'")
            end
            video_only = joinpath(srcdir, "video_only.mp4")
            run(`ffmpeg -y -loglevel error -f concat -safe 0 -i $list_path -c:v libx264 -pix_fmt yuv420p $video_only`)
            run(`ffmpeg -y -loglevel error -i $video_only -f lavfi -i "sine=frequency=700:duration=4" -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest $src_b`)
        end
        tmpB = joinpath(dir, "chainB_raw")
        specs_b = splice_fragments(src_b, tmpB; n_fragments=2, overlap_frames=15, fps=25, with_audio=true, seed=11)

        # Both chains' fragments are combined into one directory, renamed so
        # neither chain's default frag_NNN.mp4 naming collides with the
        # other's.
        frag_dir = joinpath(dir, "fragments")
        mkpath(frag_dir)
        path_to_original_a = Dict{String,Int}()
        for (i, s) in enumerate(specs_a)
            dest = joinpath(frag_dir, "chainA_$(lpad(i, 3, '0')).mp4")
            cp(s.path, dest)
            path_to_original_a[dest] = s.original_index
        end
        chainB_paths = String[]
        for (i, s) in enumerate(specs_b)
            dest = joinpath(frag_dir, "chainB_$(lpad(i, 3, '0')).mp4")
            cp(s.path, dest)
            push!(chainB_paths, dest)
        end

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out])
        @test exit_code == 2  # succeeded, but chain B's fragments are flagged as orphans

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))

        # The longer chain (A, 3 fragments) is what `order` recovers, in its
        # true original order, read back through path_to_original the same
        # way the happy-path test does.
        @test length(report.order) == length(specs_a)
        recovered_original_order = [path_to_original_a[report.fragments[i]] for i in report.order]
        @test recovered_original_order == collect(1:length(specs_a))

        # Every one of chain B's fragments - the shorter chain - ends up in
        # orphans, exactly, not merely "orphans is non-empty".
        orphan_paths = Set(report.fragments[i] for i in report.orphans)
        @test orphan_paths == Set(chainB_paths)
    end
end

@testset "Integration: --hints=filename still reports ambiguity, never silently resolves it" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        # Same duration_s=16, n_fragments=4, overlap_frames=15, seed=5 as the
        # existing "flagged ambiguity from injected near-duplicate" test
        # above, where duration_s=16 (not 8 or 10) is what keeps each
        # fragment's ~4.48s length comfortably clear of the boundary
        # extractor's 3.0s audio window (see that test's comment for the
        # full root cause): the point of this test is that --hints=filename
        # does not change what gets reported, only (when it does anything
        # at all) which edge wins a genuine tie.
        generate_source_clip(src; duration_s=16, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        specs = splice_fragments(src, frag_dir; n_fragments=4, overlap_frames=15, fps=25,
                                  with_audio=true, inject_duplicate=true, seed=5)

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out, "--hints=filename"])
        @test exit_code == 2  # the injected duplicate still surfaces as a flagged ambiguity

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        @test !isempty(report.ambiguities)
        @test all(s -> haskey(s, :hint_assisted), report.splices)

        path_to_original = Dict(s.path => s.original_index for s in specs)
        recovered_original_order = [path_to_original[report.fragments[i]] for i in report.order]
        @test recovered_original_order == 1:4
    end
end

@testset "Integration: --hints=path (explicit file) end to end on a stripped-name fixture" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=8, fps=25, width=160, height=120, with_audio=true)

        frag_dir = joinpath(dir, "fragments")
        specs = splice_fragments(src, frag_dir; n_fragments=4, overlap_frames=15, fps=25,
                                  with_audio=true, shuffle_order=true, strip_names=true, seed=9)

        # A hand-written hints file, in true original order, using the
        # actual (stripped, uninformative) basenames on disk - exactly what
        # a user would write after inspecting the fragments themselves.
        ordered_specs = sort(specs; by = s -> s.original_index)
        hints_path = joinpath(dir, "hints.txt")
        write(hints_path, join([basename(s.path) for s in ordered_specs], "\n"))

        out = joinpath(dir, "out.mp4")
        exit_code = Recension.main(["assemble", frag_dir, "-o", out, "--hints=$(hints_path)"])
        @test exit_code == 0

        report = JSON3.read(read(joinpath(dirname(out), "report.json"), String))
        path_to_original = Dict(s.path => s.original_index for s in specs)
        recovered_original_order = [path_to_original[report.fragments[i]] for i in report.order]
        @test recovered_original_order == 1:4
    end
end

@testset "Integration: --hints referencing an absent fragment errors out" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=6, fps=25, width=160, height=120, with_audio=true)
        frag_dir = joinpath(dir, "fragments")
        splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=12, fps=25, with_audio=true)

        hints_path = joinpath(dir, "hints.txt")
        write(hints_path, "does_not_exist.mp4\n")

        out = joinpath(dir, "out.mp4")
        @test_throws ErrorException Recension.main(["assemble", frag_dir, "-o", out, "--hints=$(hints_path)"])
    end
end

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
        # shuffle_order are both false here), so head_offset_frames=56,
        # overlap_frames=57 below are expected to reproduce exactly - verify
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
        @test report.splices[1].head_offset_frames == 56
        @test report.splices[1].overlap_frames == 57
        # The property the trimmer consumes (cut_frame_to = h + k = 113, as in
        # test_cli.jl), asserted on its own so it is not only implied by the
        # exact tie-break split above.
        @test report.splices[1].head_offset_frames + report.splices[1].overlap_frames == 113
    end
end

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
        # A --max-rewind of 1.0s well below the true 90-frame (3.6s) rewind
        # on fragment 2's head means the 1 -> 2 edge is never discovered;
        # today's orphan handling applies to fragment 1, and the unaffected
        # 2 -> 3 edge still assembles cleanly, rather than a wrong splice or
        # a crash.
        #
        # NOTE on the actual exclusion mechanism, traced directly rather
        # than assumed: at --max-rewind=1.0, Stage 1's wide head-audio
        # window (sized from max_rewind_s) is only 1 second (8000 samples
        # at BOUNDARY_AUDIO_SAMPLE_RATE) wide, far short of this fixture's
        # genuine duplicate span (cut_frame_to reaches 113 frames = 4.52s
        # once discovered at a larger --max-rewind, see the Stage 1
        # orchestration test in test_cli.jl). Cross-correlating fragment 1's
        # 3-second tail audio against that 1-second head window therefore
        # scores far below REWIND_AUDIO_FLOOR (~0.0006 rescaled, confirmed
        # by direct instrumentation) - it is the audio floor veto that
        # excludes this pair, not a frame-domain cap on Stage 1's own local
        # video search (that cap exists too, as of the Finding 2 fix below,
        # but never gets the chance to matter here: the audio floor already
        # stops Stage 1 before any local video search runs, and Stage 2 is
        # skipped outright whenever both fragments have audio). A fixture
        # that puts the frame-domain cap itself under test, rather than the
        # audio floor, is exercised directly in test_cli.jl ("Stage 1's
        # local video search never returns a splice beyond --max-rewind").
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
