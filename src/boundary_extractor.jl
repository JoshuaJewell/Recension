using FileIO

const BOUNDARY_AUDIO_SAMPLE_RATE = 8000

## start_offset is meaningful only for edge == :head: it shifts the window's
## start forward by that many frames instead of always beginning at frame 0,
## so a caller can extract a local window positioned deeper into the
## fragment (the rewind-splice search's Stage 1/2 need this; :tail
## extraction has no equivalent, per the head-only scope decision in
## docs/superpowers/specs/2026-08-01-recension-rewind-splice-design.md).
function extract_boundary_frames(path::String, info::FragmentInfo, edge::Symbol, window_frames::Int; start_offset::Int=0)
    if edge == :head
        start_frame = start_offset
        n = max(0, min(window_frames, info.frame_count - start_frame))
    else
        n = min(window_frames, info.frame_count)
        start_frame = max(0, info.frame_count - n)
    end
    end_frame = start_frame + n
    return mktempdir() do dir
        vf = "trim=start_frame=$start_frame:end_frame=$end_frame,setpts=PTS-STARTPTS"
        pattern = joinpath(dir, "f_%04d.png")
        ## `-fps_mode passthrough`: without it the image muxer assumes 25 fps
        ## after `trim` and drops or repeats frames of any other rate.
        run(`ffmpeg -y -loglevel error -i $path -vf $vf -fps_mode passthrough $pattern`)
        ## Numeric order: past f_9999.png the names grow a digit, and a plain
        ## string sort would put f_10000.png between f_1000.png and f_1001.png.
        files = filter(f -> endswith(f, ".png"), readdir(dir; join=true))
        sort!(files; by = f -> parse(Int, match(r"f_(\d+)\.png$", f)[1]))
        return [load(f) for f in files]
    end
end

function extract_boundary_audio(path::String, info::FragmentInfo, edge::Symbol, window_s::Float64; sample_rate::Int=BOUNDARY_AUDIO_SAMPLE_RATE)
    if !info.has_audio
        return Float64[]
    end
    dur = min(window_s, info.duration_s)
    start_s = edge == :head ? 0.0 : max(0.0, info.duration_s - dur)
    raw = read(`ffmpeg -y -loglevel error -ss $start_s -t $dur -i $path -ac 1 -ar $sample_rate -f f64le -`)
    n = div(length(raw), 8)
    samples = Vector{Float64}(undef, n)
    io = IOBuffer(raw)
    for i in 1:n
        samples[i] = read(io, Float64)
    end
    return samples
end
