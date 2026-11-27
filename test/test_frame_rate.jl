using Test
using Recension
using JSON3

@testset "Integration: 60 fps fragments assemble" begin
    # Every other fixture is 25 fps, the PNG muxer's default rate, which hid
    # boundary windows being resampled to 25 fps (a 60-frame window of a
    # 60 fps file came back as 26 frames). At 60 fps no pair then reached
    # the minimum confidence and assembly failed with NoOverlapFoundError.
    # Only the order is asserted: on these low-diversity fixtures the exact
    # overlap length at 60 fps is not pinned down (see the hand-off).
    mktempdir() do dir
        src = joinpath(dir, "source.mp4")
        generate_source_clip(src; duration_s=8, fps=60, width=160, height=120, with_audio=true)
        frag_dir = joinpath(dir, "fragments")
        splice_fragments(src, frag_dir; n_fragments=3, overlap_frames=15, fps=60, with_audio=true)
        out = joinpath(dir, "out.mp4")
        @test Recension.main(["assemble", frag_dir, "-o", out]) == 0
        report = JSON3.read(read(joinpath(dir, "report.json"), String))
        @test collect(report.order) == [1, 2, 3]
        @test isfile(out)
    end
end
