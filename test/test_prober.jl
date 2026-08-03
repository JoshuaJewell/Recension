using Test
using Recension

@testset "Prober" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=3, fps=25, width=160, height=120, with_audio=true)
        info = Recension.probe_fragment(src)
        @test info.path == src
        @test info.fps == 25.0
        @test info.width == 160
        @test info.height == 120
        @test info.vcodec == "h264"
        @test info.pix_fmt == "yuv420p"
        @test info.frame_count == 75
        @test info.has_audio == true
        @test info.acodec == "aac"
        @test info.sample_rate == 44100
        @test info.channels == 1
        @test isapprox(info.duration_s, 3.0; atol=0.05)

        src_no_audio = joinpath(dir, "source_silent.mp4")
        generate_source_clip(src_no_audio; duration_s=2, fps=25, width=160, height=120, with_audio=false)
        info2 = Recension.probe_fragment(src_no_audio)
        @test info2.has_audio == false
        @test info2.acodec === nothing
        @test info2.sample_rate === nothing
        @test info2.channels === nothing
    end
end
