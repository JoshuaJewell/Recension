using Test
using Recension

@testset "Hints" begin
    @test Recension.extract_filename_rank("frag_010.mp4") == 10
    @test Recension.extract_filename_rank("GX010007.mp4") == 10007
    @test Recension.extract_filename_rank("clip.mp4") === nothing
    @test Recension.extract_filename_rank("frag.010.mp4") == 10

    mktempdir() do dir
        fragment_paths = [joinpath(dir, "frag_003.mp4"), joinpath(dir, "frag_001.mp4"), joinpath(dir, "frag_002.mp4")]
        for p in fragment_paths
            touch(p)
        end

        ranks = Recension.build_hint_ranks(fragment_paths, "filename")
        @test ranks == Dict(1 => 3, 2 => 1, 3 => 2)

        # Non-contiguous digit-derived ranks (e.g. GoPro-style chaptered
        # filenames) must be dense-ranked to 1, 2, 3 rather than left as the
        # raw numbers 10, 25, 99, so that a gap of 1 between adjacent hints
        # means the same thing here as it does in explicit-file mode.
        noncontig_paths = [joinpath(dir, "clip_099.mp4"), joinpath(dir, "clip_010.mp4"), joinpath(dir, "clip_025.mp4")]
        for p in noncontig_paths
            touch(p)
        end
        noncontig_ranks = Recension.build_hint_ranks(noncontig_paths, "filename")
        @test noncontig_ranks == Dict(1 => 3, 2 => 1, 3 => 2)

        no_digit_paths = [joinpath(dir, "a.mp4"), joinpath(dir, "b.mp4")]
        for p in no_digit_paths
            touch(p)
        end
        @test isempty(Recension.build_hint_ranks(no_digit_paths, "filename"))

        hints_path = joinpath(dir, "hints.txt")
        write(hints_path, "frag_002.mp4\n\n  frag_003.mp4  \nfrag_001.mp4\n")
        explicit_ranks = Recension.build_hint_ranks(fragment_paths, hints_path)
        @test explicit_ranks == Dict(3 => 1, 1 => 2, 2 => 3)

        partial_hints_path = joinpath(dir, "partial_hints.txt")
        write(partial_hints_path, "frag_002.mp4\nfrag_003.mp4\n")
        partial_ranks = Recension.build_hint_ranks(fragment_paths, partial_hints_path)
        @test partial_ranks == Dict(3 => 1, 1 => 2)
        @test !haskey(partial_ranks, 2)

        duplicate_hints_path = joinpath(dir, "duplicate_hints.txt")
        write(duplicate_hints_path, "frag_001.mp4\nfrag_002.mp4\nfrag_001.mp4\n")
        duplicate_ranks = Recension.build_hint_ranks(fragment_paths, duplicate_hints_path)
        @test duplicate_ranks == Dict(2 => 3, 3 => 2)

        bad_hints_path = joinpath(dir, "bad_hints.txt")
        write(bad_hints_path, "frag_999.mp4\n")
        @test_throws ErrorException Recension.build_hint_ranks(fragment_paths, bad_hints_path)

        @test_throws ErrorException Recension.build_hint_ranks(fragment_paths, joinpath(dir, "does_not_exist.txt"))
    end
end
