using Graphs

struct OverlapGraph
    g::SimpleDiGraph
    n::Int
    edges::Dict{Tuple{Int,Int}, OverlapCandidate}
end

function build_overlap_graph(n::Int, candidates::Vector{OverlapCandidate})
    g = SimpleDiGraph(n)
    edges = Dict{Tuple{Int,Int}, OverlapCandidate}()
    for c in candidates
        add_edge!(g, c.from, c.to)
        edges[(c.from, c.to)] = c
    end
    return OverlapGraph(g, n, edges)
end
