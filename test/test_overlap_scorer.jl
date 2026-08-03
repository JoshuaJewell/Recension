using Test
using Recension

@testset "OverlapScorer" begin
    # Build synthetic hash sequences: a shared 6-hash run at the tail of `A`
    # and the head of `B`, with distinct hashes before/after.
    shared = UInt64[0x1, 0x2, 0x3, 0x4, 0x5, 0x6]
    a_only = UInt64[0xAA, 0xAB, 0xAC]
    b_only = UInt64[0xBA, 0xBB, 0xBC]
    tail_hashes = vcat(a_only, shared)     # length 9, last 6 are the overlap
    head_hashes = vcat(shared, b_only)     # length 9, first 6 are the overlap
    from_frame_count = 20

    cand = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes)
    @test cand !== nothing
    @test cand.overlap_frames == 6
    @test cand.cut_frame_from == from_frame_count - 6
    @test cand.cut_frame_to == 6
    @test cand.visual_confidence == 1.0
    @test cand.combined_confidence == 1.0

    audio_hint = Recension.AudioOffsetCandidate(6, 0.9)
    cand_with_audio = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes; audio_hint=audio_hint)
    @test cand_with_audio.audio_confidence == 0.9
    @test cand_with_audio.combined_confidence == 0.8 * 1.0 + 0.2 * 0.9

    # No plausible overlap: completely unrelated hash sequences (all bits complementary)
    no_match = Recension.score_overlap(1, 2, UInt64[0xAAAAAAAAAAAAAAAA, 0xAAAAAAAAAAAAAAAA, 0xAAAAAAAAAAAAAAAA], from_frame_count, UInt64[0x5555555555555555, 0x5555555555555555, 0x5555555555555555]; min_confidence=0.6)
    @test no_match === nothing

    # Audio floor veto: a strong visual match (visual_confidence == 1.0) must
    # still be rejected outright when the audio hint's score falls below
    # AUDIO_FLOOR, regardless of how strong the visual signal is.
    low_audio_hint = Recension.AudioOffsetCandidate(6, 0.05)
    cand_low_audio = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes; audio_hint=low_audio_hint)
    @test cand_low_audio === nothing

    # Direct reproduction of the original bug's exact failure mode: a short
    # coincidental match (k=4) that is bit-for-bit perfect purely by
    # construction, competing against a genuine longer overlap (k=14) that
    # carries a single bit of expected re-encoding noise and so is NOT
    # perfect. Picking on raw confidence alone would let the short perfect
    # match win (1.0 > 0.99888); `score_overlap` must instead prefer the
    # longer, more thoroughly evidenced match via the LENGTH_PENALTY term.
    #
    # Construction: a 14-hash run whose positions 11-14 are an exact repeat
    # of positions 1-4. `head_hashes2`'s first 14 entries are this run
    # untouched; `tail_hashes2`'s last 14 entries are the same run with a
    # single bit flipped at position 5 (chosen well outside the repeated
    # tail). This makes the true, full 14-frame comparison (tail's last 14
    # against head's first 14) differ by exactly one bit, while the
    # misaligned 4-frame comparison (tail's actual last 4, which are the
    # untouched repeat of positions 1-4, against head's actual first 4,
    # which are positions 1-4 themselves) comes out bit-for-bit identical
    # by construction - exactly the kind of coincidental short match a
    # dHash collision can produce on real footage.
    h = UInt64[0x0101010101010101, 0x0202020202020202, 0x0303030303030303, 0x0404040404040404,
               0x0505050505050505, 0x0606060606060606, 0x0707070707070707, 0x0808080808080808,
               0x0909090909090909, 0x0A0A0A0A0A0A0A0A]
    shared14 = vcat(h[1:10], h[1:4])   # positions 11-14 repeat positions 1-4 exactly
    noisy14 = copy(shared14)
    noisy14[5] = xor(noisy14[5], 0x1)  # single-bit noise, outside the repeated tail

    junk_before = UInt64[0xDEADBEEF00000001, 0xDEADBEEF00000002, 0xDEADBEEF00000003]
    junk_after = UInt64[0xCAFEBABE00000001, 0xCAFEBABE00000002, 0xCAFEBABE00000003]
    tail_hashes2 = vcat(junk_before, noisy14)
    head_hashes2 = vcat(shared14, junk_after)
    from_frame_count2 = 30

    cand2 = Recension.score_overlap(1, 2, tail_hashes2, from_frame_count2, head_hashes2)
    @test cand2 !== nothing
    @test cand2.overlap_frames == 14
    @test isapprox(cand2.visual_confidence, 1.0 - (1.0 / 14) / 64.0; atol=1e-9)

    # Mirror image of the case immediately above: here the GENUINE overlap is
    # the short one (k=4, bit-perfect) and the competitor is a longer,
    # spurious near-match (k=14) that is only coincidentally similar, not
    # bit-perfect. LENGTH_PENALTY is smaller for longer k, so this checks
    # that the penalty does not overcorrect into always preferring length:
    # a longer candidate whose raw confidence is meaningfully worse must
    # still lose to a shorter, genuinely perfect one.
    #
    # Construction: head's first 14 hashes are a fixed, mutually distinct
    # run; head's first 4 of those are copied verbatim to tail's last 4
    # (the genuine k=4 overlap). Tail's other 10 positions of the 14-window
    # are close-but-not-equal variants of head's positions 1-10 (each
    # differs by a handful of bits), giving k=14 a real but meaningfully
    # imperfect raw confidence (~0.80) rather than a near-miss.
    head14 = UInt64[0x1111111111111111, 0x2222222222222222, 0x3333333333333333, 0x4444444444444444,
                     0x5555555555555555, 0x6666666666666666, 0x7777777777777777, 0x8888888888888888,
                     0x9999999999999999, 0xAAAAAAAAAAAAAAAA, 0xBBBBBBBBBBBBBBBB, 0xCCCCCCCCCCCCCCCC,
                     0xDDDDDDDDDDDDDDDD, 0xEEEEEEEEEEEEEEEE]
    junk_after3 = UInt64[0x0F0F0F0F0F0F0F0F, 0x1F1F1F1F1F1F1F1F]
    head_hashes3 = vcat(head14, junk_after3)

    tail_window10 = UInt64[0x1111111111111110, 0x2222222222222220, 0x3333333333333330, 0x4444444444444440,
                            0x5555555555555550, 0x6666666666666660, 0x7777777777777770, 0x8888888888888880,
                            0x9999999999999990, 0xAAAAAAAAAAAAAAA0]
    genuine4 = head_hashes3[1:4]
    junk_before3 = UInt64[0xF0F0F0F0F0F0F0F0, 0xF1F1F1F1F1F1F1F1, 0xF2F2F2F2F2F2F2F2]
    tail_hashes3 = vcat(junk_before3, tail_window10, genuine4)
    from_frame_count3 = 50

    cand3 = Recension.score_overlap(1, 2, tail_hashes3, from_frame_count3, head_hashes3)
    @test cand3 !== nothing
    @test cand3.overlap_frames == 4
    @test cand3.visual_confidence == 1.0

    # Direct reconstruction of the adversarial reviewer's exact failing
    # scenario from the v3 report: a clear genuine winner (k=20, raw
    # confidence ~0.999) competing against a spurious bit-perfect
    # coincidental match (k=12, raw confidence 1.0) that would have flipped
    # the result under v3's additive audio term when the audio estimate was
    # wrong by only 7-11 frames. Construction: an 8-hash base run repeated
    # to build a 20-hash self-similar sequence whose positions 9-20 are an
    # exact repeat of positions 1-12 (so a perfect coincidental match
    # naturally arises at k=12); a single bit is flipped at local position 5
    # of the tail's 20-window (outside the repeated 9-20 tail), so the full
    # k=20 comparison is off by exactly one bit while the k=12 sub-window is
    # untouched and stays bit-perfect.
    base8 = UInt64[0x1010101010101011, 0x2020202020202022, 0x3030303030303033, 0x4040404040404044,
                   0x5050505050505055, 0x6060606060606066, 0x7070707070707077, 0x8080808080808088]
    shared20 = vcat(base8, base8, base8[1:4])
    @assert shared20[9:20] == shared20[1:12]
    head_hashes4 = vcat(shared20, UInt64[0x0102030405060708, 0x1112131415161718])
    noisy20 = copy(shared20)
    noisy20[5] = xor(noisy20[5], 0x1)
    tail_hashes4 = vcat(UInt64[0xDEAD000000000001, 0xDEAD000000000002, 0xDEAD000000000003], noisy20)
    from_frame_count4 = 60

    # Without audio, the length-adjusted gate must already pick the genuine
    # k=20 overlap: adjusted(20) = 0.99921875 - 0.5/20 = 0.97421875 versus
    # adjusted(12) = 1.0 - 0.5/12 = 0.95833333, a margin of ~0.0159 that
    # comfortably clears AUDIO_TIE_MARGIN (0.01).
    cand4_noaudio = Recension.score_overlap(1, 2, tail_hashes4, from_frame_count4, head_hashes4)
    @test cand4_noaudio !== nothing
    @test cand4_noaudio.overlap_frames == 20
    @test isapprox(cand4_noaudio.visual_confidence, 1.0 - (1.0 / 20) / 64.0; atol=1e-9)

    # An audio hint whose expected_overlap_frames is wrong by 8 frames (in
    # the 7-11 frame range the reviewer identified as realistic estimation
    # error), pointing exactly at the spurious k=12 candidate, must have NO
    # effect: k=12's adjusted score (0.95833) is not within AUDIO_TIE_MARGIN
    # of the best (0.97421875 - 0.01 = 0.96421875), so it never enters the
    # contention set and the gate cannot touch this decision. This is the
    # single most important assertion in this file.
    audio_hint4 = Recension.AudioOffsetCandidate(0, 0.9)
    cand4_audio = Recension.score_overlap(1, 2, tail_hashes4, from_frame_count4, head_hashes4;
                                           audio_hint=audio_hint4, expected_overlap_frames=12)
    @test cand4_audio !== nothing
    @test cand4_audio.overlap_frames == 20

    # A genuine near-tie, where the gate should let audio decide. Period-5
    # self-similar 25-hash sequence whose positions 6-25 exactly repeat
    # positions 1-20 (so k=20 is a perfect embedded match); a single bit is
    # flipped at local position 1 of the tail's 25-window (only affecting
    # the k=25 comparison), giving adjusted(25) = 0.999375 - 0.5/25 =
    # 0.979375 and adjusted(20) = 1.0 - 0.5/20 = 0.975, a margin of only
    # ~0.0044 - genuinely inside AUDIO_TIE_MARGIN (0.01), unlike the
    # adversarial case above. Without audio, k=25 wins narrowly; with audio
    # correctly pointing at k=20, the gate recognises the real tie and lets
    # audio decide in k=20's favour.
    base5 = UInt64[0x1010101010101011, 0x2020202020202022, 0x3030303030303033, 0x4040404040404044, 0x5050505050505055]
    shared25 = vcat(base5, base5, base5, base5, base5)
    @assert shared25[6:25] == shared25[1:20]
    head_hashes5 = vcat(shared25, UInt64[0x0102030405060708])
    noisy25 = copy(shared25)
    noisy25[1] = xor(noisy25[1], 0x1)
    tail_hashes5 = vcat(UInt64[0xBEEF000000000001, 0xBEEF000000000002], noisy25)
    from_frame_count5 = 70

    cand5_noaudio = Recension.score_overlap(1, 2, tail_hashes5, from_frame_count5, head_hashes5)
    @test cand5_noaudio !== nothing
    @test cand5_noaudio.overlap_frames == 25

    audio_hint5 = Recension.AudioOffsetCandidate(0, 0.9)
    cand5_audio = Recension.score_overlap(1, 2, tail_hashes5, from_frame_count5, head_hashes5;
                                           audio_hint=audio_hint5, expected_overlap_frames=20)
    @test cand5_audio !== nothing
    @test cand5_audio.overlap_frames == 20

    @testset "OverlapCandidate hint fields default safely" begin
        # score_overlap's own 8-argument construction must still resolve, now
        # defaulting the two new fields rather than erroring.
        shared = UInt64[0x1, 0x2, 0x3, 0x4, 0x5, 0x6]
        a_only = UInt64[0xAA, 0xAB, 0xAC]
        b_only = UInt64[0xBA, 0xBB, 0xBC]
        tail_hashes = vcat(a_only, shared)
        head_hashes = vcat(shared, b_only)
        cand = Recension.score_overlap(1, 2, tail_hashes, 20, head_hashes)
        @test cand.hint_agreement === nothing
        @test cand.hint_assisted == false

        # The full 10-argument form, as the assembler will use it, must also work.
        full = Recension.OverlapCandidate(1, 2, 5, 10, 5, 0.9, nothing, 0.9, 3, true)
        @test full.hint_agreement == 3
        @test full.hint_assisted == true
    end
end

@testset "OverlapScorer head_offsets grid search" begin
    # tail's last 6 hashes are the genuine overlap; head has 8 hashes of
    # unrelated "rewind" content before that same genuine overlap begins,
    # so the true match sits at h=8, k=6, not h=0.
    #
    # rewind_junk is 8 hashes, not the 4 the brief originally specified: at
    # length 4 (shorter than the 6-hash `shared` run), ANY h in 1..3 forces
    # the whole `shared` run to still land fully inside the window (since
    # the window's tail end coincides exactly with `shared`'s position in
    # head for h + k = 10), leaving only 1-3 "extra" positions compared
    # against a_only. Even with those extra positions maximally
    # (bit-complementarily) mismatched, contributing zero confidence, the
    # floor is still 6/9 = 0.667 at h=1 and 6/8 = 0.75 at h=2: both clear
    # min_confidence=0.6 regardless of what hash VALUES are chosen, since
    # this is a structural property of the array lengths, not a
    # bit-pattern coincidence. Widening rewind_junk to 8 hashes pushes the
    # true offset to h=8, so that even the worst case within the tested
    # head_offsets=0:2 range (h + k <= 2 + 9 = 11) can never reach far
    # enough to embed the full `shared` run (which needs h + k = 14): the
    # restriction is then genuinely, not just coincidentally, safe.
    shared = UInt64[0x1, 0x2, 0x3, 0x4, 0x5, 0x6]
    rewind_junk = UInt64[0xFFFFFFFFFFFFFFF8, 0xFFFFFFFFFFFFFFF9, 0xFFFFFFFFFFFFFFFA, 0xFFFFFFFFFFFFFFFB,
                          0xFFFFFFFFFFFFFFFC, 0xFFFFFFFFFFFFFFFD, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF]
    a_only = UInt64[0xAA, 0xAB, 0xAC]
    b_only = UInt64[0xBA, 0xBB, 0xBC]
    tail_hashes = vcat(a_only, shared)                # length 9
    head_hashes = vcat(rewind_junk, shared, b_only)   # length 17
    from_frame_count = 20

    cand = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes; head_offsets=0:8)
    @test cand !== nothing
    @test cand.head_offset_frames == 8
    @test cand.overlap_frames == 6
    @test cand.cut_frame_to == 14          # h + k
    @test cand.cut_frame_from == from_frame_count - 6
    @test cand.visual_confidence == 1.0

    # Restricting head_offsets to a range that excludes the true h=8 must
    # not find the rewind-offset overlap at all: the grid genuinely limits
    # what is searched, it is not silently exhaustive.
    cand_restricted = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes; head_offsets=0:2)
    @test cand_restricted === nothing

    # The default head_offsets=[0] must still reject this same rewind-shaped
    # pair outright, since the true overlap does not start at head[1]: this
    # is the "common case pays nothing extra, and finds nothing extra"
    # guarantee for a pair whose true splice needs Stage 1/2 to find.
    cand_default = Recension.score_overlap(1, 2, tail_hashes, from_frame_count, head_hashes)
    @test cand_default === nothing
end
