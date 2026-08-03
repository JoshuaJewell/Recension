using JSON3

struct FragmentInfo
    path::String
    duration_s::Float64
    fps::Float64
    width::Int
    height::Int
    pix_fmt::String
    vcodec::String
    frame_count::Int
    has_audio::Bool
    acodec::Union{String,Nothing}
    sample_rate::Union{Int,Nothing}
    channels::Union{Int,Nothing}
end

function parse_frame_rate(s::AbstractString)
    num, den = split(String(s), "/")
    d = parse(Float64, den)
    return d == 0 ? 0.0 : parse(Float64, num) / d
end

## `-count_frames` makes ffprobe actually decode the stream to populate
## `nb_read_frames`, rather than trusting the container header's own
## `nb_frames`, which was found to over-report by one specifically on
## fragments this tool itself produces (trim+re-encode).
function probe_fragment(path::String)
    raw = read(`ffprobe -v quiet -count_frames -print_format json -show_format -show_streams $path`, String)
    data = JSON3.read(raw)
    video_streams = [s for s in data.streams if s.codec_type == "video"]
    isempty(video_streams) && error("no video stream found in $(path)")
    vstream = first(video_streams)
    astreams = [s for s in data.streams if s.codec_type == "audio"]

    duration_s = parse(Float64, data.format.duration)
    fps = parse_frame_rate(vstream.r_frame_rate)
    frame_count = haskey(vstream, :nb_read_frames) ? parse(Int, String(vstream.nb_read_frames)) : round(Int, duration_s * fps)

    has_audio = !isempty(astreams)
    acodec = has_audio ? String(astreams[1].codec_name) : nothing
    sample_rate = has_audio ? parse(Int, String(astreams[1].sample_rate)) : nothing
    channels = has_audio ? Int(astreams[1].channels) : nothing

    return FragmentInfo(path, duration_s, fps, Int(vstream.width), Int(vstream.height),
                         String(vstream.pix_fmt), String(vstream.codec_name), frame_count,
                         has_audio, acodec, sample_rate, channels)
end
