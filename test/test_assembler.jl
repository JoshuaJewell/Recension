using Test
using Recension

@testset "Assembler" begin
    mk(from, to, conf) = Recension.OverlapCandidate(from, to, 5, 10, 5, conf, nothing, conf)

    # Simple linear chain: 1 -> 2 -> 3
    linear = Recension.build_overlap_graph(3, [mk(1, 2, 0.9), mk(2, 3, 0.85)])
    result = Recension.assemble_layout(linear)
    @test result.order == [1, 2, 3]
    @test length(result.cuts) == 2
    @test isempty(result.branch_points)
    @test isempty(result.orphans)

    # Branch point: fragment 1 has two candidate successors
    branchy = Recension.build_overlap_graph(3, [mk(1, 2, 0.9), mk(1, 3, 0.85)])
    branch_result = Recension.assemble_layout(branchy)
    @test branch_result.order == [1, 2]  # best edge (0.9) wins
    @test length(branch_result.branch_points) == 1
    @test branch_result.branch_points[1].first == 1
    @test branch_result.branch_points[1].second[1].to == 3
    @test branch_result.orphans == [3]

    # Isolated node: fragment 3 has no edges at all
    with_orphan = Recension.build_overlap_graph(3, [mk(1, 2, 0.9)])
    orphan_result = Recension.assemble_layout(with_orphan)
    @test orphan_result.order == [1, 2]
    @test orphan_result.orphans == [3]

    # No confident overlap anywhere
    empty_graph = Recension.build_overlap_graph(2, Recension.OverlapCandidate[])
    @test_throws Recension.NoOverlapFoundError Recension.assemble_layout(empty_graph)

    # Reciprocal edges: a genuine overlap can score non-trivially in both
    # directions (the reverse direction still shares real window content).
    # The true forward chain must win throughout, not be starved out by a
    # weaker reverse edge creating a small cycle.
    cyclic = Recension.build_overlap_graph(4, [mk(1, 2, 0.82), mk(2, 3, 0.80), mk(3, 4, 0.77),
                                                mk(4, 3, 0.647), mk(2, 1, 0.608)])
    cyclic_result = Recension.assemble_layout(cyclic)
    @test cyclic_result.order == [1, 2, 3, 4]
    @test isempty(cyclic_result.orphans)
end

@testset "Assembler hint tie-break" begin
    mk(from, to, conf) = Recension.OverlapCandidate(from, to, 5, 10, 5, conf, nothing, conf)

    # A hint that disagrees with a clear, non-tied winner has no effect at
    # all: 0.9 and 0.5 are far outside HINT_TIE_MARGIN of each other.
    clear = Recension.build_overlap_graph(3, [mk(1, 2, 0.9), mk(1, 3, 0.5)])
    hint_ranks_disagree = Dict(1 => 1, 2 => 5, 3 => 2)
    clear_result = Recension.assemble_layout(clear; hint_ranks=hint_ranks_disagree)
    @test clear_result.order == [1, 2]
    @test clear_result.cuts[1].hint_assisted == false

    # A genuine near-tie (edges within HINT_TIE_MARGIN of 0.01) is resolved
    # in the hint's favour, even though raw confidence alone would pick
    # the other edge (0.905 > 0.900).
    tied = Recension.build_overlap_graph(3, [mk(1, 2, 0.900), mk(1, 3, 0.905)])
    hint_ranks_agree = Dict(1 => 1, 2 => 2, 3 => 10)
    tied_result = Recension.assemble_layout(tied; hint_ranks=hint_ranks_agree)
    @test tied_result.order == [1, 2]
    @test tied_result.orphans == [3]
    @test length(tied_result.branch_points) == 1
    @test tied_result.branch_points[1].second[1].to == 3
    @test tied_result.cuts[1].hint_assisted == true
    @test tied_result.cuts[1].hint_agreement == 1

    # No hints at all (the default): identical to plain confidence
    # ordering, confirming hint_ranks=nothing is a true no-op. Same graph
    # as the near-tie case above, but without hints the higher raw
    # confidence (0.905) wins outright.
    unhinted_result = Recension.assemble_layout(tied)
    @test unhinted_result.order == [1, 3]

    # A genuine near-tie can be resolved by the reordering (hints were
    # supplied at all, so apply_hint_tiebreak still reshuffles the tied
    # group by hint_rank_penalty), yet the WINNING edge's own endpoints must
    # both carry a hint rank for hint_assisted to be true. Here fragment 1
    # has no hint rank at all (hints were only supplied for other,
    # unrelated fragments), so gap is nothing for both candidate edges and
    # neither one should ever be reported as hint-assisted, even though a
    # within-margin alternative existed.
    tied_unhinted_winner = Recension.build_overlap_graph(3, [mk(1, 2, 0.900), mk(1, 3, 0.905)])
    hint_ranks_other_fragments_only = Dict(2 => 2, 3 => 1)
    other_result = Recension.assemble_layout(tied_unhinted_winner; hint_ranks=hint_ranks_other_fragments_only)
    @test other_result.cuts[1].hint_assisted == false
end

@testset "Assembler preserves head_offset_frames through with_hint_fields" begin
    rewind_edge = Recension.OverlapCandidate(1, 2, 6, 14, 10, 0.95, nothing, 0.95, nothing, false, 4)
    graph = Recension.build_overlap_graph(2, [rewind_edge])
    result = Recension.assemble_layout(graph)
    @test result.cuts[1].head_offset_frames == 4
    @test result.cuts[1].cut_frame_to == 10
end
