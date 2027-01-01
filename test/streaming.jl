# Any reads and seeks must give the same as slicing the whole file.
"A stream that cannot seek and gives its bytes in small pieces, like a pipe."
mutable struct Drip <: IO; data::Vector{UInt8}; at::Int; end
Base.eof(s::Drip) = s.at >= length(s.data)
Base.bytesavailable(s::Drip) = min(777, length(s.data) - s.at)
Base.read(s::Drip, ::Type{UInt8}) = (s.at += 1; s.data[s.at])
Base.isopen(::Drip) = true
Base.seek(::Drip, _) = error("cannot seek"); Base.position(::Drip) = error("no position")

function walk(rng, r, x, steps)
    n = size(x, 1); ok = true; at = 0
    for _ in 1:steps
        if rand(rng) < 0.5
            at = rand(rng) < 0.1 ? rand(rng, (0, n)) : rand(rng, 0:n); seek(r, at)
        end
        k = rand(rng, (0, 1, 7, 500, 4096, 10_000))
        ok &= position(r) == at && read(r, k) == x[at+1:min(at + k, n), :]
        at = min(at + k, n)
        ok &= eof(r) == (at == n)
    end
    return ok
end

@testset "streaming and seeking" begin
    rng = Xoshiro(SEED + 2)
    n = 120_000; x = Dict(signals(rng, n, 2, 16))["music"]; raw = LibFLAC.encode(x, 44100, 16)
    unknown = copy(raw); unknown[22] &= 0xf0; unknown[23:26] .= 0
    small = x[1:5000, :]
    cuts = [0; sort(shuffle(rng, 1:4999)[1:40]); 5000]
    vary(variable, kw...) = flac([frame(verbatim(small[a+1:b, :], 16), a, b - a; channels=2, variable) for (a, b) in zip(cuts, cuts[2:end])]...; channels=2, frames=5000)
    for (name, y, z) in [("fixed blocks", x, raw), ("unknown length", x, unknown), ("variable blocks", small, vary(true)), ("old variable blocks", small, vary(false))]
        @testset "$name" begin
            @test readbytes(z).samples == y
            @test open_audio(r -> walk(rng, r, y, FULL ? 2000 : 200), IOBuffer(z))
            @test read_audio(Drip(z, 0)).samples == y
            # Start with a seek, before anything was read.
            @test all(at -> open_audio(r -> (seek(r, at); read(r, 10)), IOBuffer(z)) == y[at+1:at+10, :], rand(rng, 0:size(y, 1)-10, 30))
        end
    end
    open_audio(IOBuffer([zeros(UInt8, 0); raw])) do r
        @test r.samplerate == 44100 && r.channels == 2 && r.bits == 16 && r.frames == n && r.format == :flac && r.sampletype == Int32
        @test_throws ArgumentError seek(r, n + 1)
        @test_throws ArgumentError seek(r, -1)
        @test_throws DimensionMismatch read!(r, zeros(Int32, 5, 3))
        @test_throws ArgumentError read(r, -1)
        seek(r, n); @test eof(r) && read(r, 5) == zeros(Int32, 0, 2)
        seek(r, 0); @test read(r, typemax(Int)) == x
        close(r); @test_throws ArgumentError read(r, 1)
    end
    # A source that does not start at zero.
    io = IOBuffer([rand(rng, UInt8, 1234); raw]); seek(io, 1234)
    @test open_audio(r -> walk(rng, r, x, 50), io)
    r = open_audio(Drip(raw, 0)); @test_throws ArgumentError seek(r, 5)
    # The MD5 is checked on a straight read to the end, and throws there.
    q = copy(raw); q[30] ⊻= 1
    open_audio(IOBuffer(q)) do r
        @test read(r, 1000) == x[1:1000, :]
        @test_throws AudioFormatError while !eof(r); read(r, 4096); end
    end
    # No allocation per call once running.
    open_audio(IOBuffer(raw)) do r
        block = zeros(Int32, 4096, 2); read!(r, block); read!(r, block)
        go(r, block) = (for _ in 1:20; read!(r, block); end)
        @test (go(r, block); seek(r, 0); read!(r, block); @allocated go(r, block)) == 0
    end
end
