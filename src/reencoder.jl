## The shape a file's picture is shown in: sample aspect ratio x width / height,
## turned on its side when the file asks for a quarter turn (which ffmpeg applies
## before the filters). An unknown sample aspect ratio ("0:1" or absent) gives 0.
function display_aspect(path::String)
    raw = read(`ffprobe -v error -select_streams v:0 -show_entries stream=width,height,sample_aspect_ratio:stream_side_data=rotation -print_format json -i $path`, String)
    s = first(JSON3.read(raw).streams)
    num, den = parse.(Int, split(String(get(s, :sample_aspect_ratio, "0:1")), ":"))
    (num == 0 || den == 0) && return 0//1
    aspect = (num//den) * (Int(s.width)//Int(s.height))
    rotation = sum(d -> Int(round(get(d, :rotation, 0))), get(s, :side_data_list, []); init=0)
    return isodd(round(Int, rotation / 90)) ? inv(aspect) : aspect
end

## Builds one ffmpeg filter_complex trimming and concatenating every
## TrimSpec's source in a single pass, so intermediate pieces are never
## independently re-encoded (only the final output is). When `with_audio` is
## true, a parallel per-input `atrim`/`asetpts` chain is built alongside the
## video one and the concat filter interleaves both streams (`a=1`), so the
## assembled output carries audio through rather than silently dropping it.
function render_output(trims::Vector{TrimSpec}, out_path::String;
                        fps::Real, width::Int, height::Int,
                        vcodec::String="libx264", crf::Int=18,
                        with_audio::Bool=false)
    args = String["-y", "-loglevel", "error"]
    for t in trims
        append!(args, ["-i", t.source_path])
    end

    filter_parts = String[]
    ## `scale` keeps each input's display aspect by changing its sample aspect
    ## ratio, so inputs shown in different shapes reach `concat` with different
    ## SARs, and concat refuses to configure ("parameters do not match"). Only
    ## then is every piece stretched to width x height with square pixels
    ## (`setsar=1`); inputs of one shape keep it, non-square pixels included.
    square = length(unique(display_aspect(t.source_path) for t in trims)) > 1 ? ",setsar=1" : ""
    for (i, t) in enumerate(trims)
        push!(filter_parts, "[$(i-1):v]trim=start_frame=$(t.start_frame):end_frame=$(t.end_frame),setpts=PTS-STARTPTS,fps=fps=$fps,scale=$(width):$(height)$(square)[v$i]")
    end

    if with_audio
        for (i, t) in enumerate(trims)
            ## TrimSpec frames count in the SOURCE file's own frame rate
            ## (compute_trim_specs maps them back through time_scale), which
            ## under `--normalise=preserve` need not be the output `fps`.
            ## The video `trim=start_frame` above counts source frames
            ## directly; the audio cut must use the same source rate.
            src_fps = probe_fragment(t.source_path).fps
            start_s = t.start_frame / src_fps
            end_s = t.end_frame / src_fps
            push!(filter_parts, "[$(i-1):a]atrim=start=$start_s:end=$end_s,asetpts=PTS-STARTPTS[a$i]")
        end
        concat_inputs = join(["[v$i][a$i]" for i in 1:length(trims)])
        push!(filter_parts, "$(concat_inputs)concat=n=$(length(trims)):v=1:a=1[outv][outa]")
    else
        concat_inputs = join(["[v$i]" for i in 1:length(trims)])
        push!(filter_parts, "$(concat_inputs)concat=n=$(length(trims)):v=1:a=0[outv]")
    end
    filter_complex = join(filter_parts, ";")

    append!(args, ["-filter_complex", filter_complex, "-map", "[outv]"])
    with_audio && append!(args, ["-map", "[outa]"])
    append!(args, ["-c:v", vcodec, "-crf", string(crf), "-pix_fmt", "yuv420p"])
    with_audio && append!(args, ["-c:a", "aac"])
    push!(args, out_path)
    run(`ffmpeg $args`)
end
