using Test
using Recension

@testset "Normaliser" begin
    mktempdir() do dir
        matching = [joinpath(dir, "m1.mp4"), joinpath(dir, "m2.mp4")]
        for p in matching
            generate_source_clip(p; duration_s=2, fps=25, width=160, height=120, with_audio=true)
        end
        infos = Recension.probe_fragment.(matching)
        work1 = joinpath(dir, "work1")
        result = Recension.normalise_fragments(infos, work1; mode=:consistent)
        @test all(nf -> nf.working_path == nf.info.path, result)
        @test all(nf -> nf.source_path == nf.info.path, result)
        @test all(nf -> nf.time_scale == 1.0, result)

        mismatched_path = joinpath(dir, "mismatch.mp4")
        run(`ffmpeg -y -loglevel error -f lavfi -i testsrc2=size=320x240:rate=30:duration=2 -c:v libx264 -pix_fmt yuv420p $mismatched_path`)
        mismatched_info = Recension.probe_fragment(mismatched_path)
        all_infos = vcat(infos, [mismatched_info])

        work2 = joinpath(dir, "work2")
        consistent_result = Recension.normalise_fragments(all_infos, work2; mode=:consistent)
        target_fps = maximum(i.fps for i in all_infos)
        target_w = maximum(i.width for i in all_infos)
        for nf in consistent_result
            reprobed = Recension.probe_fragment(nf.working_path)
            @test reprobed.fps == target_fps
            @test reprobed.width == target_w
            @test nf.source_path == nf.working_path
        end

        work3 = joinpath(dir, "work3")
        preserve_result = Recension.normalise_fragments(all_infos, work3; mode=:preserve)
        for (orig, nf) in zip(all_infos, preserve_result)
            @test nf.info.path == nf.working_path
            reprobed = Recension.probe_fragment(nf.working_path)
            @test reprobed.fps == target_fps

            # Preserve-mode-specific behaviour, distinguishing it from
            # :consistent above: `source_path` stays the pre-normalisation
            # original (not the throwaway working copy used only for
            # matching), and any fragment that actually needed resampling
            # gets a non-1.0 `time_scale` recording the ratio back to its
            # own original fps.
            @test nf.source_path == orig.path
            if orig.fps != target_fps
                @test nf.time_scale != 1.0
                @test nf.time_scale == orig.fps / target_fps
            end
        end
    end
end
