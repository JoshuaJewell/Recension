using Test
using Recension
using JSON3

## An overlap longer than the 60-frame boundary window (3 s = 75 frames at
## 25 fps) used to be matched one window too early, at head offset 0, and
## the output repeated the 15 frames in between (265 frames for a 250-frame
## source). The picture is Conway's Life, which never repeats, so only the
## true alignment matches well.
function cut_clip(src, dst, start_s, dur_s)
    run(pipeline(`ffmpeg -v error -y -i $src -ss $start_s -t $dur_s -c:v libx264 -preset veryfast -crf 18
                  -pix_fmt yuv420p -c:a aac -b:a 96k $dst`; stdout=devnull, stderr=devnull))
end

count_frames(path) = parse(Int, strip(read(`ffprobe -v error -count_frames -select_streams v:0
    -show_entries stream=nb_read_frames -of csv=p=0 $path`, String)))

## Two fragments of a `dur_s` Life clip at `fps`, cut at `a_end` and `b_start`
## seconds; returns (overlap_frames, output_frames, total_frames).
function long_overlap_case(fps, dur_s, a_end, b_start)
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        life = "life=size=320x180:rate=$fps:seed=11:ratio=0.3:mold=20:life_color=#ffd040:death_color=#2040a0:mold_color=#802020,trim=duration=$dur_s"
        noise = "anoisesrc=color=pink:seed=7:duration=$dur_s:sample_rate=48000"
        run(pipeline(`ffmpeg -v error -y -f lavfi -i $life -f lavfi -i $noise
            -c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p -g $fps -c:a aac -b:a 96k -shortest $src`;
            stdout=devnull, stderr=devnull))
        frags = joinpath(dir, "fragments")
        mkpath(frags)
        cut_clip(src, joinpath(frags, "a.mp4"), 0, a_end)
        cut_clip(src, joinpath(frags, "b.mp4"), b_start, dur_s - b_start)
        out = joinpath(dir, "out.mp4")
        @test Recension.main(["assemble", frags, "-o", out]) == 0
        report = JSON3.read(read(joinpath(dir, "report.json"), String))
        @test collect(report.order) == [1, 2]
        return report.splices[1].overlap_frames, count_frames(out), dur_s * fps
    end
end

@testset "Overlap longer than the boundary window" begin
    # 25 fps, 3 s shared = 75 frames: Stage 0's winner fills the window (was 60, 265 frames out).
    overlap, frames, total = long_overlap_case(25, 10, 6, 3)
    @test abs(overlap - 75) <= 1
    @test abs(frames - total) <= 1
    # 60 fps, 3 s shared = 180 frames: Stage 0 picks a short near-tie; the audio says longer.
    overlap, frames, total = long_overlap_case(60, 8, 5, 2)
    @test abs(overlap - 180) <= 1
    @test abs(frames - total) <= 1
end
