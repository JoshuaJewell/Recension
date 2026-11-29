const HINT_FILENAME_MODE = "filename"

## Extracts the first run of digits in a fragment's own basename as its
## hint rank (e.g. "frag_010.mp4" -> 10; "GX010007.mp4" -> 10007), compared
## as an integer so numbering does not need to be contiguous or padded the
## same way across fragments. Returns nothing if the basename has no
## digits at all, meaning that fragment is simply unhinted.
function extract_filename_rank(path::String)
    base = basename(path)
    name_without_ext = splitext(base)[1]
    m = match(r"\d+", name_without_ext)
    return m === nothing ? nothing : tryparse(Int, m.match)
end

## Reads a plain text hints file, one filename per line, in the author's
## best-guess order. Blank lines are skipped; surrounding whitespace on
## each line is trimmed before matching against fragment basenames.
function parse_hints_file(path::String)
    isfile(path) || error("hints file not found: $(path)")
    names = String[]
    for line in eachline(path)
        ## Also strips a UTF-8 byte order mark (Windows Notepad writes one), which
        ## `strip` alone keeps, so the first name would never match.
        stripped = strip(c -> isspace(c) || c == '\ufeff', line)
        isempty(stripped) && continue
        push!(names, stripped)
    end
    return names
end

## Builds the fragment-index-to-hint-rank mapping the rest of the pipeline
## consumes. `hints_arg == HINT_FILENAME_MODE` derives ranks from digits in
## each fragment's own filename; any other value is treated as a path to
## an explicit ordering file. A listed name not matching any fragment
## actually present is an error (most likely a stale file or a typo); a
## fragment present but simply not mentioned (explicit mode) or with no
## digits at all (filename mode) is left unhinted rather than rejected. If
## the same fragment is listed more than once, its rank is whichever
## occurrence was read last; this is not an error, since a hint's job is
## only ever to nudge, never to be authoritative.
function build_hint_ranks(fragment_paths::Vector{String}, hints_arg::String)
    if hints_arg == HINT_FILENAME_MODE
        raw_ranks = Dict{Int,Int}()
        for (i, path) in enumerate(fragment_paths)
            rank = extract_filename_rank(path)
            rank !== nothing && (raw_ranks[i] = rank)
        end
        isempty(raw_ranks) && report_progress("no fragment filename contained a usable number; --hints=filename had no effect")
        ## Dense-ranks the raw digit-extracted values (1, 2, 3, ... in
        ## ascending order of the raw rank) rather than using them directly,
        ## so a gap of 1 between adjacent hints means the same thing here as
        ## it does in explicit-file mode below: real filenames (e.g. GoPro's
        ## GX010007.mp4, GX020007.mp4) are rarely numbered contiguously, and
        ## hint_rank_penalty's "gap == 1 is perfect agreement" logic would
        ## otherwise be thrown off by however far apart the raw digits are.
        distinct_sorted = sort(unique(values(raw_ranks)))
        dense_rank = Dict(v => i for (i, v) in enumerate(distinct_sorted))
        ranks = Dict{Int,Int}(i => dense_rank[v] for (i, v) in raw_ranks)
        return ranks
    end

    names = parse_hints_file(hints_arg)
    name_to_index = Dict(basename(p) => i for (i, p) in enumerate(fragment_paths))
    ranks = Dict{Int,Int}()
    for (rank, name) in enumerate(names)
        haskey(name_to_index, name) || error("hints file references a fragment not found in the directory: $(name)")
        ranks[name_to_index[name]] = rank
    end
    return ranks
end
