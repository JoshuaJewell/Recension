struct AssemblyResult
    order::Vector{Int}
    cuts::Vector{OverlapCandidate}
    branch_points::Vector{Pair{Int, Vector{OverlapCandidate}}}
    orphans::Vector{Int}
end

struct NoOverlapFoundError <: Exception
    msg::String
end
Base.showerror(io::IO, e::NoOverlapFoundError) = print(io, "NoOverlapFoundError: ", e.msg)

const HINT_TIE_MARGIN = 0.01

## The hinted rank gap between two fragments if both have a hint rank
## (`hint_ranks[to] - hint_ranks[from]`; 1 means the hint says `to`
## directly follows `from`), or nothing if either lacks one.
function hint_gap(hint_ranks::Dict{Int,Int}, c::OverlapCandidate)
    (haskey(hint_ranks, c.from) && haskey(hint_ranks, c.to)) || return nothing
    return hint_ranks[c.to] - hint_ranks[c.from]
end

## Lower is better: 0 for perfect agreement (hint_gap == 1), growing with
## how far off the hint is otherwise, and a fixed value of 1, worse than
## perfect agreement but no worse than the smallest possible disagreement,
## when neither endpoint has a hint at all. This keeps an unhinted edge
## from ever being preferred over one the hint actually endorses.
function hint_rank_penalty(hint_ranks::Union{Dict{Int,Int},Nothing}, c::OverlapCandidate)
    hint_ranks === nothing && return 0
    gap = hint_gap(hint_ranks, c)
    return gap === nothing ? 1 : abs(gap - 1)
end

## Reorders confidence-sorted edges so that, within a run of edges all
## mutually within HINT_TIE_MARGIN of the run's own top confidence (a
## genuine near-tie, gated the same way score_overlap gates its own audio
## tie-break), hint agreement decides the order instead of raw confidence.
## A run is found by walking forward from its first, highest-confidence
## member rather than binning by value, so two close scores can never be
## split apart by an arbitrary bin boundary. Edges outside any shared run
## are untouched: a clear content-evidence winner is never reordered by
## disagreeing hint data.
function apply_hint_tiebreak(edges_sorted::Vector{OverlapCandidate}, hint_ranks::Union{Dict{Int,Int},Nothing})
    hint_ranks === nothing && return edges_sorted
    result = OverlapCandidate[]
    n = length(edges_sorted)
    i = 1
    while i <= n
        group_best = edges_sorted[i].combined_confidence
        j = i
        while j < n && group_best - edges_sorted[j + 1].combined_confidence <= HINT_TIE_MARGIN
            j += 1
        end
        group = sort(edges_sorted[i:j]; by = c -> (hint_rank_penalty(hint_ranks, c), -c.combined_confidence))
        append!(result, group)
        i = j + 1
    end
    return result
end

## Constructs the final, reported copy of a winning edge with its hint
## fields filled in. OverlapCandidate is immutable and score_overlap never
## sets these, so this builds a fresh copy rather than mutating the
## instance living in graph.edges. hint_assisted is true only when a
## genuine same-from near-tie existed at the moment this edge won, i.e. at
## least one rejected alternative's confidence is within HINT_TIE_MARGIN
## of the winner's own.
function with_hint_fields(c::OverlapCandidate, hint_ranks::Union{Dict{Int,Int},Nothing}, alternatives::Vector{OverlapCandidate})
    gap = hint_ranks === nothing ? nothing : hint_gap(hint_ranks, c)
    assisted = gap !== nothing &&
        any(alt -> abs(alt.combined_confidence - c.combined_confidence) <= HINT_TIE_MARGIN, alternatives)
    return OverlapCandidate(c.from, c.to, c.overlap_frames, c.cut_frame_from, c.cut_frame_to,
                             c.visual_confidence, c.audio_confidence, c.combined_confidence, gap, assisted,
                             c.head_offset_frames)
end

## Returns true if, starting at `from` and repeatedly following already-
## chosen outgoing edges, `target` is ever reached - i.e. whether adding an
## edge from `target` to `from` would close a cycle.
function reaches(chosen_out::Dict{Int, OverlapCandidate}, from::Int, target::Int)
    cur = from
    while haskey(chosen_out, cur)
        cur = chosen_out[cur].to
        cur == target && return true
    end
    return false
end

## Greedily matches the single highest-confidence outgoing edge to each
## node (at most one outgoing, at most one incoming per node, never
## creating a cycle), processing all edges in the graph by confidence
## order rather than walking from arbitrarily-chosen start nodes. This
## correctly resolves reciprocal edge pairs (a genuine overlap can score
## non-trivially in both directions; whichever direction is stronger wins)
## without letting a weaker competing edge starve out the graph's actual
## best edge. `hint_ranks`, when given, only reorders edges within a
## genuine confidence near-tie (see apply_hint_tiebreak); it can never move
## a clear winner out of first place. Keeps only the longest resulting
## chain as `order`; every other node becomes an orphan. A branch point is
## recorded for a node only when another of its outgoing edges was
## genuinely still eligible (both endpoints unclaimed, no cycle) at the
## moment it lost to that node's winning edge; edges disqualified for
## unrelated reasons (their `to` node claimed elsewhere, or closing a
## cycle) are never reported as rejected alternatives.
function assemble_layout(graph::OverlapGraph; hint_ranks::Union{Dict{Int,Int},Nothing}=nothing)
    if isempty(graph.edges)
        throw(NoOverlapFoundError("no fragment pair reached the minimum overlap confidence"))
    end

    edges_sorted = sort(collect(values(graph.edges)); by = c -> c.combined_confidence, rev = true)
    edges_sorted = apply_hint_tiebreak(edges_sorted, hint_ranks)
    chosen_out = Dict{Int, OverlapCandidate}()
    has_incoming = Set{Int}()
    alternatives_by_from = Dict{Int, Vector{OverlapCandidate}}()

    for c in edges_sorted
        c.to in has_incoming && continue
        reaches(chosen_out, c.to, c.from) && continue
        if haskey(chosen_out, c.from)
            push!(get!(alternatives_by_from, c.from, OverlapCandidate[]), c)
        else
            chosen_out[c.from] = c
            push!(has_incoming, c.to)
        end
    end

    branch_points = Pair{Int, Vector{OverlapCandidate}}[]
    for (from, alts) in alternatives_by_from
        push!(branch_points, from => alts)
    end

    chain_starts = [v for v in 1:graph.n if !(v in has_incoming) && haskey(chosen_out, v)]
    chains = Vector{Vector{Int}}()
    for start in chain_starts
        chain = [start]
        current = start
        while haskey(chosen_out, current)
            current = chosen_out[current].to
            push!(chain, current)
        end
        push!(chains, chain)
    end

    longest = chains[argmax(length.(chains))]
    orphans = sort(setdiff(1:graph.n, longest))
    cuts = [with_hint_fields(chosen_out[longest[i]], hint_ranks, get(alternatives_by_from, longest[i], OverlapCandidate[]))
            for i in 1:length(longest) - 1]

    return AssemblyResult(longest, cuts, branch_points, orphans)
end
