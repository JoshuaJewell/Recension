using Test
using Recension

@testset "BoundaryExtractor" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=4, fps=25, width=160, height=120, with_audio=true)
        info = Recension.probe_fragment(src)

        head_frames = Recension.extract_boundary_frames(src, info, :head, 5)
        tail_frames = Recension.extract_boundary_frames(src, info, :tail, 5)
        @test length(head_frames) == 5
        @test length(tail_frames) == 5
        @test size(head_frames[1]) == (120, 160)

        # a window larger than the fragment clamps to the whole fragment
        full = Recension.extract_boundary_frames(src, info, :head, 1000)
        @test length(full) == info.frame_count

        head_audio = Recension.extract_boundary_audio(src, info, :head, 1.0)
        tail_audio = Recension.extract_boundary_audio(src, info, :tail, 1.0)
        @test length(head_audio) > 0
        @test length(tail_audio) > 0
        @test isapprox(length(head_audio), 8000; rtol=0.05)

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
    end
end
