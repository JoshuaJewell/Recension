using Test
using Recension

@testset "Trimmer" begin
    infos = [Recension.FragmentInfo("f1.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
             Recension.FragmentInfo("f2.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
             Recension.FragmentInfo("f3.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing)]
    fragments = [Recension.NormalisedFragment(infos[1], "f1.mp4", "f1.mp4", 1.0),
                 Recension.NormalisedFragment(infos[2], "f2.mp4", "f2.mp4", 1.0),
                 Recension.NormalisedFragment(infos[3], "f3.mp4", "f3.mp4", 1.0)]

    cut12 = Recension.OverlapCandidate(1, 2, 10, 90, 10, 1.0, nothing, 1.0)   # 10-frame overlap between f1 and f2
    cut23 = Recension.OverlapCandidate(2, 3, 10, 90, 10, 1.0, nothing, 1.0)
    result = Recension.AssemblyResult([1, 2, 3], [cut12, cut23], Pair{Int,Vector{Recension.OverlapCandidate}}[], Int[])

    # each fragment keeps ALL of its own frames through its natural end (the
    # earlier fragment's copy of an overlap is always the one retained); only
    # the START trims off the incoming overlap, so no frames are dropped
    specs = Recension.compute_trim_specs(fragments, result)
    @test length(specs) == 3
    @test specs[1] == Recension.TrimSpec("f1.mp4", 0, 100)
    @test specs[2] == Recension.TrimSpec("f2.mp4", 10, 100)
    @test specs[3] == Recension.TrimSpec("f3.mp4", 10, 100)

    # preserve-mode time_scale mapping: working copy ran at 2x the source fps,
    # so a cut point found on the working copy must be halved for the source
    f2_work_info = Recension.FragmentInfo("f2_work.mp4", infos[2].duration_s, infos[2].fps * 2, infos[2].width,
                                           infos[2].height, infos[2].pix_fmt, infos[2].vcodec, infos[2].frame_count * 2,
                                           infos[2].has_audio, infos[2].acodec, infos[2].sample_rate,
                                           infos[2].channels)
    scaled_fragments = [Recension.NormalisedFragment(infos[1], "f1_work.mp4", "f1.mp4", 1.0),
                         Recension.NormalisedFragment(f2_work_info, "f2_work.mp4", "f2.mp4", 0.5)]
    scaled_cut = Recension.OverlapCandidate(1, 2, 20, 80, 20, 1.0, nothing, 1.0)
    scaled_result = Recension.AssemblyResult([1, 2], [scaled_cut], Pair{Int,Vector{Recension.OverlapCandidate}}[], Int[])
    scaled_specs = Recension.compute_trim_specs(scaled_fragments, scaled_result)
    @test scaled_specs[1] == Recension.TrimSpec("f1.mp4", 0, 100)
    @test scaled_specs[2] == Recension.TrimSpec("f2.mp4", 10, 100)  # 20 * 0.5 = 10
end
