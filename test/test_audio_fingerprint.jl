using Test
using Random
using Recension

@testset "AudioFingerprint" begin
    Random.seed!(1)
    a_before = randn(500)
    overlap_content = randn(300)
    b_after = randn(500)
    tail = vcat(a_before, overlap_content)   # overlap is the LAST 300 samples of `tail`
    head = vcat(overlap_content, b_after)    # overlap is the FIRST 300 samples of `head`

    result = Recension.cross_correlate_audio(tail, head)
    @test result.overlap_samples == 300
    @test result.score > 0.3

    identical = Recension.cross_correlate_audio(overlap_content, overlap_content)
    @test isapprox(identical.score, 1.0; atol=1e-6)

    uncorrelated = Recension.cross_correlate_audio(randn(2000), randn(2000))
    @test uncorrelated.score < 0.3

    # Non-zero h, unequal tail/head lengths: the shape Stage 1 will
    # actually use (a short tail window against a much wider head window).
    # `overlap_content` is genuinely shared; `rewind_junk` sits in head
    # BEFORE it, so the true match starts h samples into head, not at its
    # very first sample.
    rewind_junk = randn(200)
    overlap_content2 = randn(300)
    a_before2 = randn(500)
    b_after2 = randn(500)
    tail2 = vcat(a_before2, overlap_content2)                  # length 800
    head2 = vcat(rewind_junk, overlap_content2, b_after2)      # length 1000

    result2 = Recension.cross_correlate_audio(tail2, head2)
    @test result2.overlap_samples == length(rewind_junk) + length(overlap_content2)

    # Regression test for the clamp bug found while verifying the above: h +
    # k can legitimately exceed tail's own length once h > 0, but the
    # function used to clamp its result to min(length(tail), length(head)),
    # silently truncating any estimate larger than tail. tail is
    # deliberately much shorter than the true h + k here (300 vs 1150) to
    # exercise exactly that case; against the old clamp this assertion
    # fails with overlap_samples == 300, not 1150.
    overlap_content3 = randn(150)
    rewind_junk3 = randn(1000)
    tail3 = vcat(randn(150), overlap_content3)                  # length 300
    head3 = vcat(rewind_junk3, overlap_content3, randn(200))    # length 1350

    result3 = Recension.cross_correlate_audio(tail3, head3)
    @test result3.overlap_samples == length(rewind_junk3) + length(overlap_content3)

    # Head SHORTER than tail (a --max-rewind below the 3 s tail window, or a
    # fragment shorter than 3 s). xcorr's :longest padding pads both inputs
    # to the longer one, so zero lag is not at length(head) here.
    overlap_content4 = randn(300)
    tail4 = vcat(randn(500), overlap_content4)                  # length 800
    head4 = vcat(overlap_content4, randn(100))                  # length 400
    result4 = Recension.cross_correlate_audio(tail4, head4)
    @test result4.overlap_samples == length(overlap_content4)
end
