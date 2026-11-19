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

    # --normalise=preserve: TrimSpec frames are in the SOURCE's own frame
    # rate, which can differ from the output fps. A 10 fps source rendered
    # into a 20 fps output: frames [0, 20) are 2 s of source, so the audio
    # must be 2 s long too (it used to be cut at 20/20 = 1 s).
    mktempdir() do dir
        src = joinpath(dir, "source_10fps.mp4")
        generate_source_clip(src; duration_s=4, fps=10, width=160, height=120, with_audio=true)

        out = joinpath(dir, "out_preserve.mp4")
        Recension.render_output([Recension.TrimSpec(src, 0, 20)], out; fps=20, width=160, height=120, with_audio=true)

        audio_s = parse(Float64, strip(read(`ffprobe -v error -select_streams a:0 -show_entries stream=duration -of csv=p=0 $out`, String)))
        @test isapprox(audio_s, 2.0; atol=0.1)
    end
end
