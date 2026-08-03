struct NormalisedFragment
    info::FragmentInfo
    working_path::String
    source_path::String
    time_scale::Float64
end

function needs_normalisation(fragments::Vector{FragmentInfo})
    fps_set = Set(f.fps for f in fragments)
    w_set = Set(f.width for f in fragments)
    h_set = Set(f.height for f in fragments)
    return length(fps_set) > 1 || length(w_set) > 1 || length(h_set) > 1
end

function resample(path::String, out_path::String, target_fps::Float64, target_w::Int, target_h::Int, has_audio::Bool)
    vf = "fps=fps=$target_fps,scale=$(target_w):$(target_h)"
    args = String["-y", "-loglevel", "error", "-i", path, "-vf", vf, "-c:v", "libx264", "-pix_fmt", "yuv420p"]
    has_audio && append!(args, ["-c:a", "aac"])
    push!(args, out_path)
    run(`ffmpeg $args`)
end

## `:consistent` resamples every fragment to a common target and carries the
## resampled copy through the rest of the pipeline (`source_path ==
## working_path`). `:preserve` resamples only a throwaway working copy used
## for matching; `source_path` stays the original file, and `time_scale`
## records `original_fps / target_fps` so a cut point found on the working
## copy's timebase can be mapped back onto the original.
function normalise_fragments(fragments::Vector{FragmentInfo}, workdir::String; mode::Symbol=:consistent)
    if !needs_normalisation(fragments)
        return [NormalisedFragment(f, f.path, f.path, 1.0) for f in fragments]
    end

    target_fps = maximum(f.fps for f in fragments)
    target_w = maximum(f.width for f in fragments)
    target_h = maximum(f.height for f in fragments)
    mkpath(workdir)

    result = NormalisedFragment[]
    for (i, f) in enumerate(fragments)
        if f.fps == target_fps && f.width == target_w && f.height == target_h
            push!(result, NormalisedFragment(f, f.path, f.path, 1.0))
            continue
        end
        working_path = joinpath(workdir, "norm_$(lpad(i, 3, '0')).mp4")
        resample(f.path, working_path, target_fps, target_w, target_h, f.has_audio)
        resampled_info = probe_fragment(working_path)
        source_path = mode == :consistent ? working_path : f.path
        time_scale = mode == :consistent ? 1.0 : f.fps / target_fps
        push!(result, NormalisedFragment(resampled_info, working_path, source_path, time_scale))
    end
    return result
end
