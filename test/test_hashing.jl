using Test
using Recension
using FileIO

@testset "Hashing" begin
    mktempdir() do dir
        p1 = joinpath(dir, "a.png")
        p2 = joinpath(dir, "a_recompressed.jpg")
        p3 = joinpath(dir, "b.png")
        run(`ffmpeg -y -loglevel error -f lavfi -i testsrc2=size=160x120:rate=25:duration=1 -frames:v 1 $p1`)
        run(`ffmpeg -y -loglevel error -i $p1 -q:v 25 $p2`)
        run(`ffmpeg -y -loglevel error -f lavfi -i smptebars=size=160x120:rate=25:duration=1 -frames:v 1 $p3`)

        img1 = load(p1)
        img2 = load(p2)
        img3 = load(p3)

        h1 = Recension.dhash(img1)
        h1_again = Recension.dhash(load(p1))
        h2 = Recension.dhash(img2)
        h3 = Recension.dhash(img3)

        @test Recension.hamming_distance(h1, h1_again) == 0
        @test Recension.hamming_distance(h1, h2) < Recension.HAMMING_MATCH_THRESHOLD
        @test Recension.hamming_distance(h1, h3) > Recension.HAMMING_MATCH_THRESHOLD
    end
end
