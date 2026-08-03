using Test

@testset "Fixtures" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=4, fps=25, width=160, height=120, with_audio=true)
        @test isfile(src)
        nb = probe_frame_count(src)
        @test nb == 100  # 4s @ 25fps

        frag_dir = joinpath(dir, "frags")
        specs = splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=10, fps=25, with_audio=true)
        @test length(specs) == 3
        for spec in specs
            @test isfile(spec.path)
            @test probe_frame_count(spec.path) == spec.end_frame - spec.start_frame
        end
        # consecutive fragments (in original order) overlap by exactly 10 frames
        @test specs[1].end_frame - specs[2].start_frame == 10
        @test specs[2].end_frame - specs[3].start_frame == 10
        @test specs[3].end_frame == nb

        gap_dir = joinpath(dir, "gapfrags")
        gap_specs = splice_fragments(src, gap_dir; n_fragments=3, overlap_frames=0, gap_frames=5, fps=25, with_audio=true)
        @test gap_specs[2].start_frame - gap_specs[1].end_frame == 5
        @test gap_specs[3].start_frame - gap_specs[2].end_frame == 5

        shuf_dir = joinpath(dir, "shufflefrags")
        shuf_specs = splice_fragments(src, shuf_dir; n_fragments=4, overlap_frames=8, fps=25, shuffle_order=true, seed=7)
        @test sort([s.original_index for s in shuf_specs]) == 1:4
        @test [s.original_index for s in shuf_specs] != 1:4  # actually shuffled, not a no-op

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
    end
end
