# Damaged files: only correct audio or an AudioFormatError, quickly and in little memory.
@testset "damage" begin
    rng = Xoshiro(SEED + 1)
    made = map([(16, 1, 300, "music"), (16, 2, 400, "music"), (24, 2, 200, "music"), (8, 2, 300, "sine"), (32, 2, 60, "music")]) do (bits, ch, n, name)
        x = Dict(signals(rng, n, ch, bits))[name]
        x, LibFLAC.encode(x, 44100, bits; level=8, blocksize=128)
    end
    firstframe(raw) = (p = 4; while true; l = raw[p+1] & 0x80 != 0; p += 4 + (Int(raw[p+2]) << 16 | Int(raw[p+3]) << 8 | raw[p+4]); l && return p; end)
    @testset "every bit of the frames" begin
        for (x, raw) in made
            q = copy(raw); missed = 0
            for i in firstframe(raw)+1:length(raw), k in 0:7
                q[i] ⊻= 0x01 << k
                r = outcome(() -> readbytes(q)); missed += !(r isa String)
                q[i] ⊻= 0x01 << k
            end
            @test missed == 0
            # Without the MD5 and the length the CRCs must do it alone.
            q[27:42] .= 0; missed = 0
            for i in firstframe(raw)+1:length(raw), k in 0:7
                q[i] ⊻= 0x01 << k
                r = outcome(() -> readbytes(q)); missed += !(r isa String)
                q[i] ⊻= 0x01 << k
            end
            @test missed == 0
        end
    end
    @testset "cut at every byte" begin
        for (x, raw) in made
            @test all(n -> outcome(() -> readbytes(raw[1:n])) isa String, 0:length(raw)-1)
            for n in 0:7:length(raw)-1
                r = outcome(() -> quietly(() -> readbytes(raw[1:n]; damaged=:recover)))
                r isa String || (k = size(r.samples, 1); @test !r.report.ok && r.samples == x[1:k, :])
            end
        end
    end
    @testset "every byte of the headers" begin
        x, raw = made[2]
        for i in 1:firstframe(raw)+12, v in (0x00, 0x01, 0x7f, 0x80, 0xff)
            q = copy(raw); q[i] = v
            r = outcome(() -> readbytes(q))
            @test r isa String || r.samples == x
            r = quietly(() -> outcome(() -> (verify(IOBuffer(q)); readbytes(q; damaged=:recover))))
            @test r isa Union{String,Audio}
        end
    end
    @testset "random damage, with the CRCs made right again" begin
        for (x, raw) in made, _ in 1:(FULL ? 3000 : 300)
            # Rebuild the first frame with its body changed, so that the decoder proper sees the damage.
            p = firstframe(raw); q = copy(raw[1:end])
            n = something(findfirst(k -> crc(raw[p+1:k], 0x8005, 16) == 0, p+12:length(raw)), 1) + p + 11
            for _ in 1:rand(rng, 1:4); q[rand(rng, p+7:n-2)] = rand(rng, UInt8); end
            c = crc(q[p+1:n-2], 0x8005, 16); q[n-1] = c >> 8; q[n] = c & 0xff
            r = outcome(() -> readbytes(q)); @test r isa String || r.samples == x
            r = outcome(() -> readbytes(q; check=false)); @test r isa Union{String,Audio}
        end
    end
    @testset "recovery keeps the timing" begin
        x = Dict(signals(rng, 20_000, 2, 16))["music"]; raw = LibFLAC.encode(x, 44100, 16; blocksize=1000)
        q = copy(raw); q[length(raw)÷2] ⊻= 0x10
        @test outcome(() -> readbytes(q)) == "wrong CRC in a frame" || outcome(() -> readbytes(q)) isa String
        a = quietly(() -> readbytes(q; damaged=:recover)); gone = a.report.problems[1].frames
        @test size(a.samples) == size(x) && length(gone) == 1000 && a.report.md5 == :mismatch && !a.report.ok
        rest = setdiff(1:20_000, gone .+ 1)
        @test a.samples[rest, :] == x[rest, :] && iszero(a.samples[gone.+1, :])
        q = copy(raw); p = firstframe(raw); q[p+30] ⊻= 0x10                    # the first frame
        a = quietly(() -> readbytes(q; damaged=:recover)); @test a.samples[1001:end, :] == x[1001:end, :] && iszero(a.samples[1:1000, :])
        @test !verify(IOBuffer(q)).ok && verify(IOBuffer(raw)).ok && verify(IOBuffer(raw)).md5 == :match
        q = copy(raw); q[30] ⊻= 1                                              # the stored MD5 itself
        @test occursin("MD5", outcome(() -> readbytes(q))) && readbytes(q; check=false).samples == x
        @test verify(IOBuffer(q)).md5 == :mismatch
        q[27:42] .= 0; @test readbytes(q).report.md5 == :not_stored
    end
    @testset "limits" begin
        x, raw = made[1]
        @test occursin("maxbytes", outcome(() -> readbytes(raw; maxbytes=100)))
        q = copy(raw); q[22] |= 0x0f; q[23:26] .= 0xff
        readbytes(raw); outcome(() -> readbytes(q))
        @test (@allocated outcome(() -> readbytes(q))) < 20_000_000
    end
end
