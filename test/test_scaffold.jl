using Test
using Recension

@testset "scaffold" begin
    @test isdefined(Recension, :main)
end
