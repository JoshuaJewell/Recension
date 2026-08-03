using Test
using Recension
using Graphs

@testset "OverlapGraph" begin
    mk(from, to, conf) = Recension.OverlapCandidate(from, to, 5, 10, 5, conf, nothing, conf)
    candidates = [mk(1, 2, 0.9), mk(2, 3, 0.8), mk(1, 3, 0.5)]

    graph = Recension.build_overlap_graph(3, candidates)
    @test nv(graph.g) == 3
    @test ne(graph.g) == 3
    @test graph.edges[(1, 2)].combined_confidence == 0.9
    @test outneighbors(graph.g, 1) == [2, 3] || outneighbors(graph.g, 1) == [3, 2]
end
