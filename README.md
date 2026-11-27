# Recension

Reconstructs a seamless source video from a set of spliced, overlapping
fragments, inferring order, alignment, and splice points purely from each
fragment's own content. This is the video analogue of de-novo genome
assembly, where a sequencer's overlapping reads, with no reference genome,
are stitched back into one contiguous molecule purely from where they
overlap each other.

## Background

A "recension", in textual criticism, is the reconstruction of an
authoritative text from several imperfect, overlapping witnesses. That is
a similar description of the problem this tool solves for video: a source
recording split, shuffled, and spliced with no reliable index of how the
pieces fit back together, only the fact that consecutive fragments share
some tail-to-head span of identical or near-identical footage.

The method is the one Sanger sequencing and de-novo assembly use on DNA
reads: extract a short, comparable window from each fragment's two ends,
score every candidate pairing by how well one fragment's tail matches
another's head, and let the strongest chain of pairwise agreements assemble
itself, exactly as an assembler infers a contig from nothing but its mutual
overlaps. Where two candidate matches score closely enough to be a genuine
tie, then a non-authoritative ordering hint (a fragment's own filename
numbering, or an author's best guess) is used to break it, if supplied.

## How it works

### Probing and normalisation

Every fragment is probed with `ffprobe`, asking it to decode-count frames.
If fragments differ in frame rate or resolution, `--normalise=consistent`
resamples every fragment to one common target and assembles from the
resampled copies; `--normalise=preserve` resamples only a throwaway working
copy for matching, sourcing the final output from each fragment's original
quality.

### Perceptual hashing and boundary matching

A short window at each fragment's head and tail (60 frames, 3 seconds of
audio, by default) is extracted with `ffmpeg` and reduced to a 64-bit
gradient hash per frame (an 8x9 greyscale thumbnail compared pixel to
right-hand neighbour), robust to the brightness, contrast, and recompression
drift between two copies of what was originally the same footage. Two
windows are compared frame by frame at every candidate overlap length by
Hamming distance between their hashes, discounted per length so a short,
coincidental near-match cannot outscore a longer one of greater confidence.

### Staged, audio-guided rewind search

Fragments that cut back into already-shown footage before their real
continuation begins (a rewound tape, a re-clapped take) are handled by
widening the search in stages. A fixed-size window at frame zero is tried
first; if both fragments carry audio, a wide cross-correlation against the
tail estimates roughly where the rewind ends, and a small visual window is
searched there instead of at frame zero; failing that, the visual window
itself doubles outward, uncorroborated by audio, up to `--max-rewind`
seconds, and is held to a stricter length and confidence floor. Audio is a
veto and a tie-breaker but doesn't substitute visual agreement: a low audio
correlation kills a coincidental visual match outright, and a real audio
estimate only ever chooses between visual candidates already tied within a
hundredth of each other.

### Overlap graph and greedy assembly

Every accepted pairwise candidate becomes a directed edge in a graph over
all fragments; assembly claims edges in descending confidence order, at most
one outgoing and one incoming edge per fragment and never a cycle, and keeps
the single longest resulting chain as the final order. A fragment that lost
a genuinely eligible alternative edge is recorded as a branch point, and a
fragment that joined no chain at all is reported as an orphan.

### Ordering hints

`--hints=filename` derives each fragment's place from the digits already in
its own filename (GoPro's `GX010007.mp4`-style numbering included);
`--hints=<path>` instead reads a plain text file, one fragment filename per
line. Either way, hints reorder candidates already tied within a hundredth of
each other in content-evidence confidence which avoids it manufacturing a
splice that visual scoring does not already support.

### Trimming, re-encoding, and reporting

Once the order and every splice point are settled, each fragment is trimmed
only at its head, by exactly the overlap the previous fragment already
contributes. Every fragment is trimmed and concatenated in a single
`ffmpeg filter_complex` pass, so only the final output is re-encoded.
Alongside the output, Recension writes a `report.json` and a human-readable
`report.txt` detailing the inferred order, every splice's overlap length,
rewind offset, and confidence, and any orphaned fragments or ambiguous branch
points that were flagged.

## Prerequisites

- Julia 1.12 or later (`julia = "1.12"` in `Project.toml`; install via
  [juliaup](https://github.com/JuliaLang/juliaup), and make sure `julia` is on
  your `PATH`, since `bin/recension` runs `julia`)
- `ffmpeg` and `ffprobe` on `PATH` (tested against ffmpeg 7.1.5). Both are
  required: `ffprobe` reads each fragment and `ffmpeg` extracts the matching
  windows and renders the output. Install them with your system's package
  manager (for example `sudo apt install ffmpeg` on Debian or Ubuntu).

## Setup

    julia --project=. -e 'using Pkg; Pkg.instantiate()'

`Project.toml` lists 7 direct dependencies; the committed `Manifest.toml`
pins 217 packages in total (Julia standard libraries included), so the first
run downloads and precompiles a good number of packages.

## Usage

    bin/recension assemble <fragments_dir> -o <output> [options]

For example, `bin/recension assemble ./fragments -o out.mp4`.
`<fragments_dir>` is a directory whose top-level `.mp4`, `.mov`, `.mkv` and
`.avi` files (matched case-insensitively) are the fragments; `-o` / `--output`
is required. The report files are written next to the output file, in the
same directory: `report.json` and `report.txt` (here `./report.json` and
`./report.txt`), overwriting any existing ones.

Options:

- `--normalise=consistent|preserve` (default `consistent`): how to handle
  fragments whose fps/resolution differ from each other. `consistent`
  resamples everything to one common target before assembly. `preserve`
  only resamples throwaway working copies used for matching, and sources
  the final output from each fragment's original quality.
- `--min-confidence=N` (default `0.6`): minimum combined confidence
  (0.0-1.0) for an overlap to be accepted.
- `--hints=filename|<path>` (default: no hints): opt-in ordering hints that
  break near-ties in confidence between candidate splices. `filename`
  derives each fragment's hint rank from the digits in its own filename
  (e.g. `frag_010.mp4`, `GX010007.mp4`). A path instead names a plain text
  file, one fragment filename per line, in order.
- `--max-rewind=N` (default `90.0`, seconds): the ceiling on how much
  rewind (replayed content at a fragment's head, before its continuation
  begins) Recension will search for on a pair whose true overlap is not at
  the head's very first frame. When both fragments in a pair have audio,
  the rewind search first tries an audio-guided estimate; if that is not
  confident enough (or simply wrong for that particular pair), a visual-only
  widening search also runs, the same fallback used when a fragment has no
  audio track at all. Because that visual search has no audio to corroborate
  it, a match it finds must be both long enough and confident enough to be
  accepted, which is harder than the audio-supported searches above it.

Recension exits `0` on a clean assembly, or `2` if the assembly succeeded
but still flagged orphaned fragments or ambiguous branch points worth a
look. A missing fragments directory, a directory with no fragment files or an
invalid `--normalise` value stops with an error message instead.

### Reading `report.json`

- `fragments` lists the fragment file paths, sorted by filename. `order`,
  and the `from` and `to` of each entry in `splices`, are 1-based positions
  in that `fragments` list; `orphans` uses the same positions.
- `splices[].overlap_frames` is the overlap length in frames.
- `splices[].head_offset_frames` is what this README calls the rewind
  offset: the number of frames at the start of the `to` fragment that replay
  earlier footage before its overlap with the previous fragment begins
  (`0` means no rewind). `report.txt` mentions it only when it is above 0.

## Running the tests

    julia --project=. -e 'using Pkg; Pkg.test()'

The tests need `ffmpeg` and `ffprobe` on `PATH` as well.

`test/fixtures/generator.jl` synthesises the test fragments: a test-pattern
source video is spliced into fragments with a configurable overlap, gap, and fidelity loss,
giving every test a fixture whose true splice points are known in advance
and checked against.

## Moving forward

- **Hash-bucket pre-filtering.** Scoring is currently every ordered pair of
  fragments against every other, cheap per pair but O(n^2) overall. Worth
  revisiting with a pre-filter (bucket fragments by a coarse hash before
  scoring in full) if fragment counts grow large enough for it to matter.
- **A stream-copy fast path.** Every assembly currently re-encodes its
  output in full, even when a fragment's own codec, resolution, and
  framerate already match; a lossless trim-and-concat path for the common
  case where re-encoding may not be necessary.
- **Tail-side rewind.** The rewind search widens only a fragment's head; a
  symmetrical tail-side search may also be valuable.

## Licence

Copyright © 2026 Joshua Benjamin Jewell.

Source code is licensed under the [GNU Affero General Public License v3.0](LICENSE).

This documentation (README.md) is licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

