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

@testset "BoundaryExtractor: frame rates other than 25 fps" begin
    # The PNG image sequence muxer used to fall back to 25 fps after the
    # trim filter and drop or duplicate frames to match it, so a 60-frame
    # window of a 30 fps file came back as 51 frames.
    mktempdir() do dir
        src = joinpath(dir, "source30.mp4")
        generate_source_clip(src; duration_s=4, fps=30, width=160, height=120, with_audio=false)
        info = Recension.probe_fragment(src)
        @test info.fps == 30.0
        @test length(Recension.extract_boundary_frames(src, info, :head, 60)) == 60
        @test length(Recension.extract_boundary_frames(src, info, :tail, 60)) == 60
        @test length(Recension.extract_boundary_frames(src, info, :head, 10; start_offset=50)) == 10
        @test length(Recension.extract_boundary_frames(src, info, :head, 1000)) == info.frame_count
    end
end

@testset "BoundaryExtractor: windows longer than 9999 frames stay in order" begin
    # Frame n has luma n mod 256 (25 fps, so only the ordering is tested).
    # A --max-rewind of a few minutes asks for head windows this long, and
    # the PNG names then run past f_9999.png.
    mktempdir() do dir
        src = joinpath(dir, "long.mp4")
        run(`ffmpeg -y -loglevel error -f lavfi -i "nullsrc=s=16x16:r=25:d=402,format=gray,geq=lum=N-256*floor(N/256)" -c:v libx264 -qp 0 -pix_fmt yuv444p $src`)
        info = Recension.probe_fragment(src)
        frames = Recension.extract_boundary_frames(src, info, :head, 10050)
        @test length(frames) == 10050
        luma = [round(Int, 255 * Float64(Recension.Gray(f[8, 8]))) for f in frames]
        # within 1 for the YUV->RGB round trip; a frame out of place is off by far more
        @test all(abs.(luma .- [mod(n, 256) for n in 0:length(frames) - 1]) .<= 1)
    end
end
