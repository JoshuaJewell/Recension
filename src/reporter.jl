using JSON3

function write_report(json_path::String, txt_path::String, fragments::Vector{FragmentInfo},
                       result::AssemblyResult, normalisation_notes::Vector{String})
    splices = [(from = c.from, to = c.to, overlap_frames = c.overlap_frames,
                head_offset_frames = c.head_offset_frames,
                visual_confidence = c.visual_confidence, audio_confidence = c.audio_confidence,
                combined_confidence = c.combined_confidence, hint_assisted = c.hint_assisted) for c in result.cuts]
    ambiguities = [(fragment = bp.first,
                    alternatives = [(to = alt.to, combined_confidence = alt.combined_confidence) for alt in bp.second])
                   for bp in result.branch_points]

    payload = (order = result.order,
               fragments = [f.path for f in fragments],
               splices = splices,
               ambiguities = ambiguities,
               orphans = result.orphans,
               normalisation_notes = normalisation_notes)

    open(json_path, "w") do io
        JSON3.write(io, payload)
    end

    open(txt_path, "w") do io
        println(io, "Recension assembly report")
        println(io, "==========================")
        println(io, "Order: ", join([fragments[i].path for i in result.order], " -> "))
        println(io, "Splices:")
        for c in result.cuts
            println(io, "  ", fragments[c.from].path, " -> ", fragments[c.to].path,
                    " (overlap ", c.overlap_frames, " frames, confidence ", round(c.combined_confidence; digits=2), ")")
            if c.head_offset_frames > 0
                println(io, "    fragment ", fragments[c.to].path, "'s head had ", c.head_offset_frames,
                        " frames of rewind trimmed ahead of the ", c.overlap_frames, "-frame overlap")
            end
            if c.hint_assisted
                println(io, "    resolved by filename/order hint, confidences were tied within ", HINT_TIE_MARGIN)
            end
        end
        if !isempty(result.branch_points)
            println(io, "Ambiguities:")
            for bp in result.branch_points
                println(io, "  fragment ", fragments[bp.first].path, " had ", length(bp.second), " rejected alternative(s)")
            end
        end
        if !isempty(result.orphans)
            println(io, "Orphan fragments (excluded, no confident match): ",
                    join([fragments[i].path for i in result.orphans], ", "))
        end
        if !isempty(normalisation_notes)
            println(io, "Normalisation notes:")
            for note in normalisation_notes
                println(io, "  ", note)
            end
        end
    end
end
