# Single frames, valid and invalid, made by the separate writer in util.jl.
@testset "frames" begin
    rng = Xoshiro(SEED)
    x = Int32.(rand(rng, -100:100, 32, 2))
    good = verbatim(x, 16)
    @test readbytes(flac(frame(good, 0, 32))).samples == x[:, 1:1]
    fails(bytes, reason) = (r = outcome(() -> readbytes(bytes)); r isa String && occursin(reason, r) || (@show r; false))

    @testset "header fields" begin
        for (kw, reason) in [(; reserved1=1) => "reserved", (; reserved2=1) => "reserved", (; bcode=0) => "reserved block size",
            (; rcode=15) => "sample rate", (; ccode=11) => "reserved channel", (; dcode=3) => "reserved bit depth", (; sync=0x3ffd) => "start of a FLAC frame",
            (; badcrc8=1) => "CRC in a frame header", (; badcrc16=1) => "wrong CRC in a frame", (; rcode=10) => "sample rates", (; dcode=6) => "bit depths"]
            # The second frame, so that the first gives the format.
            @test fails(flac(frame(good, 0, 32), frame(good, 1, 32; kw...)), reason)
        end
        unaligned(b, c) = (put!(b, 8 << 1, 8); put!(b, 0, 10); foreach(_ -> put!(b, 1, 1), 1:32))
        @test readbytes(flac(frame(unaligned, 0, 32))).samples == zeros(32, 1)
        @test fails(flac(frame(unaligned, 0, 32; padding=1)), "padding")
        @test fails(flac(frame((b, c) -> (put!(b, 0, 8); put!(b, 7, 16)), 0, 65536)), "65536")
        @test fails(flac(frame(good, 5, 32)), "earlier audio is missing")
        @test fails(flac(frame(good, 0, 32), frame(good, 2, 32), frame(good, 3, 32)), "out of order")
        @test fails(flac(frame(good, 0, 32), frame(verbatim(x[1:16, :], 16), 1, 16), frame(good, 2, 32)), "block size changes")
    end
    @testset "STREAMINFO disagrees with the frames" begin
        @test fails(flac(frame(good, 0, 32); channels=2), "numbers of channels")
        @test fails(flac(frame(good, 0, 32); bits=24), "bit depths")
        @test fails(flac(frame(good, 0, 32); rate=48000), "sample rates")
        a = quietly(() -> readbytes(flac(frame(good, 0, 32); channels=2, bits=24); damaged=:recover))
        @test a.samples == x[:, 1:1] && a.bits == 16 && !a.report.ok
        @test fails(flac(frame(good, 0, 32); frames=31), "runs past")
        @test fails(flac(frame(good, 0, 32); frames=33), "ends after 32 of 33")
        @test fails(flac(frame(good, 0, 32), frame(good, 1, 32); frames=32), "more audio")
        @test fails(flac(frame(good, 0, 32); frames=Int64(2)^36 - 1), "ends after")       # no huge allocation
    end
    @testset "subframes" begin
        sub(f) = flac(frame((b, c) -> f(b), 0, 32))
        rice0!(b, n; order=0) = (put!(b, order, 6); foreach(_ -> put!(b, 1, 1), 1:n))
        lpc(shift; precision=2, coef=1, kind=32, n=31) = sub(b -> (put!(b, kind << 1, 8); put!(b, 100, 16); put!(b, precision - 1, 4); put!(b, shift, 5); put!(b, coef, precision); put!(b, 0, 2); put!(b, 0, 4); put!(b, 0, 4); foreach(_ -> put!(b, 1, 1), 1:n)))
        @test readbytes(lpc(0)).samples == fill(100, 32, 1)
        @test fails(lpc(-1), "negative shift")
        @test fails(lpc(0; precision=16), "precision")
        @test fails(sub(b -> put!(b, 0x80, 8)), "reserved bit")
        for kind in [2:7; 13:31]; @test fails(sub(b -> put!(b, kind << 1, 8)), "reserved subframe"); end
        @test fails(sub(b -> (put!(b, 8 << 1, 8); put!(b, 2, 2))), "reserved residual")
        @test fails(sub(b -> (put!(b, 8 << 1, 8); put!(b, 0, 2); put!(b, 6, 4))), "partition order")
        @test fails(sub(b -> (put!(b, 1, 8); put!(b, 0, 15); put!(b, 1, 1))), "no bits left")        # more wasted bits than bits
        @test fails(sub(b -> (put!(b, 9 << 1, 8); put!(b, 32767, 16); put!(b, 0, 6); put!(b, 2, 4); foreach(_ -> put!(b, 6, 3), 1:31))), "out of range")
        @test fails(flac(frame((b, c) -> (put!(b, 63 << 1, 8)), 0, 16)), "longer than its block")
        # Escaped partitions, with 0 and 5 bits, and wasted bits.
        r = sub(b -> (put!(b, 8 << 1 | 1, 8); put!(b, 1, 3); put!(b, 0, 2); put!(b, 1, 4); put!(b, 15, 4); put!(b, 0, 5); put!(b, 15, 4); put!(b, 5, 5); foreach(i -> put!(b, i - 8, 5), 0:15)))
        @test readbytes(r).samples == 8 .* [zeros(Int, 16); -8:7;;]
        # One long run of zeros, across several loads.
        r = sub(b -> (put!(b, 8 << 1, 8); put!(b, 0, 6); put!(b, 0, 4); put!(b, 0, 300); put!(b, 1, 1); foreach(_ -> put!(b, 1, 1), 1:31)))
        @test readbytes(r).samples[1:2] == [150, 0]
    end
    @testset "ID3 tags around the audio" begin
        f = flac(frame(good, 0, 32)); v2 = [b"ID3"; 3; 0; 0; 0; 0; 2; 44; zeros(UInt8, 300)]; foot = [b"ID3"; 4; 0; 0x10; 0; 0; 0; 20; zeros(UInt8, 30)]
        @test readbytes([v2; foot; f; b"TAG"; zeros(UInt8, 125)]).samples == x[:, 1:1]
        @test fails(v2, "not a FLAC")
        @test fails([f; 1:60], "start of a FLAC frame")
        @test fails([b"OggS"; zeros(UInt8, 60)], "Ogg")
        @test fails(UInt8[], "not a FLAC")
    end
end
