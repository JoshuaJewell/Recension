using Test
using Recension
using JSON3

@testset "Reporter" begin
    mktempdir() do dir
        infos = [Recension.FragmentInfo("a.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
                 Recension.FragmentInfo("b.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
                 Recension.FragmentInfo("c.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
                 Recension.FragmentInfo("d.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing)]
        ordinary_cut = Recension.OverlapCandidate(1, 2, 10, 90, 10, 0.95, nothing, 0.95)
        hinted_cut = Recension.OverlapCandidate(2, 4, 8, 92, 8, 0.9, nothing, 0.9, 1, true)
        branch_alt = Recension.OverlapCandidate(1, 3, 8, 92, 8, 0.7, nothing, 0.7)
        result = Recension.AssemblyResult([1, 2, 4], [ordinary_cut, hinted_cut], [1 => [branch_alt]], [3])

        json_path = joinpath(dir, "report.json")
        txt_path = joinpath(dir, "report.txt")
        Recension.write_report(json_path, txt_path, infos, result, ["fragment 2: resampled to 25fps/160x120"])

        @test isfile(json_path)
        @test isfile(txt_path)

        data = JSON3.read(read(json_path, String))
        @test data.order == [1, 2, 4]
        @test length(data.splices) == 2
        @test data.splices[1].overlap_frames == 10
        @test data.splices[1].combined_confidence == 0.95
        @test data.splices[1].hint_assisted == false
        @test data.splices[2].hint_assisted == true
        @test length(data.ambiguities) == 1
        @test data.ambiguities[1].fragment == 1
        @test data.orphans == [3]
        @test length(data.normalisation_notes) == 1

        txt = read(txt_path, String)
        @test occursin("a.mp4", txt)
        @test occursin("orphan", lowercase(txt))
        @test occursin("hint", lowercase(txt))
        @test !occursin("rewind", txt)
    end
end

@testset "Reporter surfaces head_offset_frames" begin
    mktempdir() do dir
        infos = [Recension.FragmentInfo("a.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing),
                 Recension.FragmentInfo("b.mp4", 4.0, 25.0, 160, 120, "yuv420p", "h264", 100, false, nothing, nothing, nothing)]
        rewind_cut = Recension.OverlapCandidate(1, 2, 14, 86, 201, 0.95, nothing, 0.95, nothing, false, 187)
        result = Recension.AssemblyResult([1, 2], [rewind_cut], Pair{Int, Vector{Recension.OverlapCandidate}}[], Int[])

        json_path = joinpath(dir, "report.json")
        txt_path = joinpath(dir, "report.txt")
        Recension.write_report(json_path, txt_path, infos, result, String[])

        data = JSON3.read(read(json_path, String))
        @test data.splices[1].head_offset_frames == 187
        @test data.splices[1].overlap_frames == 14

        txt = read(txt_path, String)
        @test occursin("187 frames of rewind", txt)
        @test occursin("14-frame overlap", txt)
    end
end
