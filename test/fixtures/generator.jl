module Fixtures

using Random

export generate_source_clip, splice_fragments, FragmentSpec, probe_frame_count

## Ground truth record for one spliced-out fragment.
struct FragmentSpec
    path::String
    original_index::Int
    start_frame::Int
    end_frame::Int
    has_audio::Bool
end

## DejaVu Sans ships in fonts-dejavu-core, which Debian's ffmpeg pulls in.
const FIXTURE_FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"

function probe_frame_count(path::String)
    out = read(`ffprobe -v error -select_streams v:0 -show_entries stream=nb_frames -of csv=p=0 $path`, String)
    return parse(Int, strip(out))
end

## Concatenates several structurally unrelated ffmpeg test-pattern generators
## (not variations of one formula) so that content far apart in the source
## is never coincidentally self-similar at dHash's coarse resolution, while
## each generator's own natural per-frame animation still gives strong
## true-match recall within a segment. Frame counts are computed exactly
## (not from possibly-non-integer per-segment durations) so total output
## length is always exactly round(duration_s * fps) regardless of how it
## divides among segments.
function generate_source_clip(path::String; duration_s::Real=10, fps::Real=25,
                               width::Int=160, height::Int=120, with_audio::Bool=true)
    generators = ["testsrc2", "smptebars", "rgbtestsrc", "zoneplate"]
    n = length(generators)
    total_frames = round(Int, duration_s * fps)
    lengths = fill(div(total_frames, n), n)
    lengths[end] += total_frames - sum(lengths)

    return mktempdir() do dir
        seg_paths = String[]
        for (i, (gen, len)) in enumerate(zip(generators, lengths))
            len <= 0 && continue
            seg_path = joinpath(dir, "seg_$(i).mp4")
            ## This generator was `gradients` until it was found to be
            ## fundamentally non-reproducible on this project's ffmpeg
            ## (7.1.5): its raw pixel output (verified with `-f rawvideo`,
            ## upstream of any encoder) differed between runs even at frame
            ## zero and even with `seed` and `c0`/`c1` pinned - i.e. the
            ## randomness is not governed by any documented option and is
            ## presumably wall-clock-seeded internally. `zoneplate` is a
            ## purely mathematical, per-frame-animated pattern with no seed
            ## or colour-randomisation option at all, and was verified
            ## byte-identical across 5 repeated invocations.
            src = "$(gen)=size=$(width)x$(height):rate=$(fps)"
            run(`ffmpeg -y -loglevel error -f lavfi -i $src -frames:v $len -c:v libx264 -threads 1 -pix_fmt yuv420p $seg_path`)
            push!(seg_paths, seg_path)
        end
        list_path = joinpath(dir, "list.txt")
        open(list_path, "w") do io
            for p in seg_paths
                println(io, "file '$(p)'")
            end
        end
        video_only = joinpath(dir, "video_only.mp4")
        run(`ffmpeg -y -loglevel error -f concat -safe 0 -i $list_path -c:v libx264 -threads 1 -pix_fmt yuv420p $video_only`)

        args = String["-y", "-loglevel", "error", "-i", video_only]
        with_audio && append!(args, ["-f", "lavfi", "-i", "aevalsrc=sin(1000*t*t):duration=$(duration_s)"])
        ## The font is pinned: with none named, drawtext takes fontconfig's
        ## default sans, which differs between machines (Noto Sans on a full
        ## desktop, DejaVu Sans where ffmpeg pulled in only fonts-dejavu-core).
        ## The 24 px glyphs are a large part of each 160x120 frame's dHash, so
        ## the exact rewind splits asserted in test_cli.jl and
        ## test_integration.jl changed with the font.
        append!(args, ["-vf", "drawtext=fontfile=$(FIXTURE_FONT):text='%{frame_num}':x=10:y=10:fontcolor=white:fontsize=24:box=1:boxcolor=black"])
        append!(args, ["-c:v", "libx264", "-threads", "1", "-pix_fmt", "yuv420p"])
        with_audio && append!(args, ["-c:a", "aac", "-shortest"])
        push!(args, path)
        run(`ffmpeg $args`)
        path
    end
end

## Computes (start_frame, end_frame) windows, 0-based half-open, so that
## consecutive windows share exactly `overlap_frames` (or are separated by
## exactly `gap_frames`, when overlap_frames is 0), covering the source
## up to `nb_frames`.
function fragment_windows(nb_frames::Int, n_fragments::Int, overlap_frames::Int, gap_frames::Int)
    frag_len = ceil(Int, (nb_frames + (n_fragments - 1) * (overlap_frames - gap_frames)) / n_fragments)
    advance = frag_len - overlap_frames + gap_frames
    windows = Tuple{Int,Int}[]
    for i in 0:(n_fragments - 1)
        s = i * advance
        e = min(s + frag_len, nb_frames)
        push!(windows, (s, e))
    end
    windows[end] = (windows[end][1], nb_frames)
    return windows
end

function extract_fragment(source_path::String, out_path::String, start_frame::Int, end_frame::Int,
                           fps::Real, has_audio::Bool; transform::Symbol=:none)
    vf = "trim=start_frame=$start_frame:end_frame=$end_frame,setpts=PTS-STARTPTS"
    if transform == :resize_fps
        vf *= ",scale=iw/2:ih/2,fps=fps=$(fps/2)"
    end
    args = String["-y", "-loglevel", "error", "-i", source_path, "-vf", vf]
    if has_audio
        start_s = start_frame / fps
        dur_s = (end_frame - start_frame) / fps
        append!(args, ["-af", "atrim=start=$start_s:duration=$dur_s,asetpts=PTS-STARTPTS"])
    end
    crf = transform == :none ? "18" : "32"
    append!(args, ["-c:v", "libx264", "-threads", "1", "-crf", crf, "-pix_fmt", "yuv420p"])
    has_audio && append!(args, ["-c:a", "aac"])
    push!(args, out_path)
    run(`ffmpeg $args`)
end

## Splices `source_path` into `n_fragments` fragments with the given overlap
## (or gap) between consecutive fragments. `transform_pattern`:
## - :none          every fragment uses the same encode settings as the source
## - :alternate     even-indexed fragments (0-based) are recompressed/resized
##                   to simulate worst-case mismatched fidelity
## `inject_duplicate` appends one extra near-duplicate of fragment index 1
## (0-based) at the end, to create a deliberate ambiguity for the assembler.
## `rewind_frames` widens fragment 2's window backwards by that many source
## frames, so its head replays content already seen at the end of fragment
## 1 before its genuine new continuation begins, the "rewind" shape this
## project's overlap search exists to find.
function splice_fragments(source_path::String, out_dir::String;
                           n_fragments::Int, overlap_frames::Int, gap_frames::Int=0,
                           fps::Real, with_audio::Bool=true,
                           transform_pattern::Symbol=:none,
                           shuffle_order::Bool=false, strip_names::Bool=false,
                           inject_duplicate::Bool=false, rewind_frames::Int=0, seed::Int=1)
    mkpath(out_dir)
    nb_frames = probe_frame_count(source_path)
    windows = fragment_windows(nb_frames, n_fragments, overlap_frames, gap_frames)

    if rewind_frames > 0
        n_fragments < 2 && error("rewind_frames requires at least 2 fragments")
        s2, e2 = windows[2]
        s2 - rewind_frames < 0 && error("rewind_frames exceeds available source content before fragment 2")
        windows[2] = (s2 - rewind_frames, e2)
    end

    specs = FragmentSpec[]
    for (i, (s, e)) in enumerate(windows)
        transform = (transform_pattern == :alternate && iseven(i - 1)) ? :resize_fps : :none
        name = strip_names ? "f_$(randstring(seed + i, 8)).mp4" : "frag_$(lpad(i, 3, '0')).mp4"
        path = joinpath(out_dir, name)
        extract_fragment(source_path, path, s, e, fps, with_audio; transform=transform)
        push!(specs, FragmentSpec(path, i, s, e, with_audio))
    end

    if inject_duplicate && length(specs) >= 2
        dup_source = specs[2]
        dup_path = joinpath(out_dir, strip_names ? "f_$(randstring(seed + 999, 8)).mp4" : "frag_dup.mp4")
        extract_fragment(source_path, dup_path, dup_source.start_frame, dup_source.end_frame, fps, with_audio; transform=:resize_fps)
        push!(specs, FragmentSpec(dup_path, dup_source.original_index, dup_source.start_frame, dup_source.end_frame, with_audio))
    end

    if shuffle_order
        Random.seed!(seed)
        shuffle!(specs)
    end
    return specs
end

## Small local helper: deterministic pseudo-random alphanumeric string, used
## only to strip informative ordering from generated filenames.
function randstring(seed::Int, n::Int)
    rng = MersenneTwister(seed)
    chars = collect("abcdefghijklmnopqrstuvwxyz0123456789")
    return String([chars[rand(rng, 1:length(chars))] for _ in 1:n])
end

end # module Fixtures
