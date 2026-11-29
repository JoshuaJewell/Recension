using Test
using Recension

@testset "Reencoder: inputs of different aspect ratios" begin
    # `scale` keeps the display aspect by changing the sample aspect ratio,
    # so a 160x90 input scaled to 160x120 carries SAR 4:3 while a 160x120
    # input keeps 1:1, and the concat filter refused to configure
    # ("Input link ... parameters ... do not match"). Fragments shot at
    # different aspect ratios therefore could not be rendered.
    mktempdir() do dir
        wide = joinpath(dir, "wide.mp4")
        square = joinpath(dir, "square.mp4")
        generate_source_clip(square; duration_s=2, fps=25, width=160, height=120, with_audio=false)
        generate_source_clip(wide; duration_s=2, fps=25, width=160, height=90, with_audio=false)
        out = joinpath(dir, "out.mp4")
        Recension.render_output([Recension.TrimSpec(square, 0, 50), Recension.TrimSpec(wide, 10, 50)], out;
                                fps=25, width=160, height=120)
        info = Recension.probe_fragment(out)
        @test (info.width, info.height, info.frame_count) == (160, 120, 90)
    end
end

@testset "Integration: one fragment at another aspect ratio" begin
    # The same, end to end: a fragment recorded at 16:9 with square pixels
    # among 4:3 ones. --normalise=consistent resamples it to 160x120, which
    # gives it SAR 4:3, and the final render failed.
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=6, fps=25, width=160, height=120, with_audio=false)
        frag_dir = joinpath(dir, "fragments")
        splice_fragments(src, frag_dir; n_fragments=2, overlap_frames=20, fps=25, with_audio=false)
        f2 = joinpath(frag_dir, "frag_002.mp4")
        tmp = joinpath(dir, "f2_wide.mp4")
        run(`ffmpeg -y -loglevel error -i $f2 -vf scale=160:90,setsar=1 -c:v libx264 -crf 18 -pix_fmt yuv420p $tmp`)
        mv(tmp, f2; force=true)
        out = joinpath(dir, "out.mp4")
        @test Recension.main(["assemble", frag_dir, "-o", out]) in (0, 2)
        @test isfile(out)
    end
end

@testset "Hints file with a UTF-8 byte order mark" begin
    # Notepad on Windows saves UTF-8 with a BOM; it used to stay on the first
    # name, which then matched no fragment and stopped the run with an error.
    mktempdir() do dir
        paths = [joinpath(dir, "a.mp4"), joinpath(dir, "b.mp4")]
        foreach(touch, paths)
        hints = joinpath(dir, "hints.txt")
        write(hints, "﻿b.mp4\r\na.mp4\r\n")
        @test Recension.build_hint_ranks(paths, hints) == Dict(2 => 1, 1 => 2)
    end
end

sar_of(path) = readchomp(`ffprobe -v error -select_streams v:0 -show_entries stream=sample_aspect_ratio -of csv=p=0 $path`)

@testset "Reencoder: non-square pixels that every input shares are kept" begin
    # Anamorphic footage (DV, DVD rips: 720x576 shown at 16:9) joins as it
    # is; forcing square pixels would show the result squashed to 5:4.
    mktempdir() do dir
        paths = [joinpath(dir, "$n.mp4") for n in ("a", "b")]
        for p in paths
            run(`ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=1:size=720x576:rate=25 -vf setsar=64/45 -c:v libx264 -pix_fmt yuv420p $p`)
        end
        out = joinpath(dir, "out.mp4")
        Recension.render_output([Recension.TrimSpec(p, 0, 25) for p in paths], out;
                                fps=25, width=720, height=576)
        @test sar_of(out) == "64:45"
        # one of them resampled to another size still has the same shape
        small = joinpath(dir, "small.mp4")
        run(`ffmpeg -y -loglevel error -i $(paths[2]) -vf scale=360:288,setsar=64/45 -c:v libx264 -pix_fmt yuv420p $small`)
        Recension.render_output([Recension.TrimSpec(paths[1], 0, 25), Recension.TrimSpec(small, 0, 25)], out;
                                fps=25, width=720, height=576)
        @test sar_of(out) == "64:45"
        @test Recension.probe_fragment(out).frame_count == 50
    end
end

@testset "Reencoder: a rotated clip counts by the shape it is shown in" begin
    # Phone footage: stored 640x360 with a 90 degree rotation, which ffmpeg
    # applies before the filters. Joined to an unrotated 640x360 clip the
    # shapes differ, whatever the stored sizes say.
    mktempdir() do dir
        flat = joinpath(dir, "flat.mp4")
        turned = joinpath(dir, "turned.mp4")
        run(`ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=1:size=640x360:rate=25 -c:v libx264 -pix_fmt yuv420p $flat`)
        run(`ffmpeg -y -loglevel error -display_rotation 90 -i $flat -c copy $turned`)
        @test Recension.display_aspect(flat) == 16//9
        @test Recension.display_aspect(turned) == 9//16
        out = joinpath(dir, "out.mp4")
        Recension.render_output([Recension.TrimSpec(flat, 0, 25), Recension.TrimSpec(turned, 0, 25)], out;
                                fps=25, width=640, height=360)
        @test sar_of(out) == "1:1"
        @test Recension.probe_fragment(out).frame_count == 50
    end
end
