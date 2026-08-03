using Test
using Recension

@testset "Reencoder" begin
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=4, fps=25, width=160, height=120, with_audio=false)

        trims = [Recension.TrimSpec(src, 0, 40), Recension.TrimSpec(src, 60, 100)]
        out = joinpath(dir, "out.mp4")
        Recension.render_output(trims, out; fps=25, width=160, height=120)

        @test isfile(out)
        info = Recension.probe_fragment(out)
        @test info.frame_count == 80  # (40-0) + (100-60)
        @test info.width == 160
        @test info.height == 120
        @test info.has_audio == false
    end

    mktempdir() do dir
        src = joinpath(dir, "source_audio.mp4")
        generate_source_clip(src; duration_s=4, fps=25, width=160, height=120, with_audio=true)

        trims = [Recension.TrimSpec(src, 0, 40), Recension.TrimSpec(src, 60, 100)]
        out = joinpath(dir, "out_audio.mp4")
        Recension.render_output(trims, out; fps=25, width=160, height=120, with_audio=true)

        @test isfile(out)
        info = Recension.probe_fragment(out)
        @test info.frame_count == 80
        @test info.width == 160
        @test info.height == 120
        @test info.has_audio == true
    end
end
