# The writing functions: pieces, threads, files, seek tables and wrong calls.
"A stream that cannot seek, like a pipe."
struct Pipeish <: IO; out::IOBuffer; end
Base.unsafe_write(p::Pipeish, q::Ptr{UInt8}, n::UInt) = unsafe_write(p.out, q, n)
Base.write(p::Pipeish, b::UInt8) = write(p.out, b)

@testset "writing" begin
    rng = Xoshiro(SEED + 4)
    x = Dict(signals(rng, 150_000, 2, 24))["music"]; n = size(x, 1)
    whole(; kw...) = (io = IOBuffer(); write_audio(io, x, 44100; bits=24, format=:flac, kw...); take!(io))
    one = whole(threads=1)
    @testset "the output does not depend on threads or pieces" begin
        for t in (2, 3, 8), level in (1, 5, 8); @test whole(threads=t; level) == whole(threads=1; level); end
        for (frames, threads) in ((n, 1), (n, 4))
            io = IOBuffer()
            create_audio(io; samplerate=44100, channels=2, bits=24, format=:flac, frames, threads) do w
                at = 0
                while at < n; k = min(rand(rng, 0:9000), n - at); @test write(w, view(x, at+1:at+k, :)) == k; at += k; end
            end
            @test take!(io) == one
        end
    end
    @testset "seek table" begin
        y = repeat(x, 8); rate = 8000                              # 150 s
        for frames in (nothing, size(y, 1))
            io = IOBuffer(); create_audio(w -> write(w, y), io; samplerate=rate, channels=2, bits=24, format=:flac, frames)
            raw = take!(io); a = readbytes(raw); @test a.samples == y
            table = a.metadata.seektable; @test length(table) == 15 && issorted(table; by=p -> p.sample) && table[1].sample == 0
            start = PureFLAC.FlacDecoder(PureFLAC.BitReader(IOBuffer(raw))).firstframe
            for (k, p) in enumerate(table)
                h = PureFLAC.parse_header(raw, Int(start + p.offset) + 1, 16)
                @test h.number * 4096 == p.sample && h.blocksize == p.frames && p.sample <= (k - 1) * 10rate < p.sample + p.frames
            end
        end
        # Far more points than places: the table is thinned, and stays valid.
        io = IOBuffer(); create_audio(w -> write(w, y), io; samplerate=100, channels=2, bits=24, format=:flac)
        table = readbytes(take!(io)).metadata.seektable
        @test 50 <= length(table) <= 100 && allunique(p.sample for p in table) && issorted(table; by=p -> p.sample)
    end
    @testset "streams that cannot seek" begin
        p = Pipeish(IOBuffer()); write_audio(p, x, 44100; bits=24, format=:flac)
        a = readbytes(take!(p.out)); @test a.samples == x && a.report.md5 == :match
        for frames in (nothing, n)
            p = Pipeish(IOBuffer()); create_audio(w -> write(w, x), p; samplerate=44100, channels=2, bits=24, format=:flac, frames)
            raw = take!(p.out); a = readbytes(raw)
            @test a.samples == x && a.report.md5 == :not_stored && isempty(a.metadata.seektable) && audio_info(IOBuffer(raw)).frames == frames
            @test LibFLAC.decode(raw).samples == x
        end
        # FLAC that starts part-way through a stream.
        io = IOBuffer(); write(io, "before"); write_audio(io, x, 44100; bits=24, format=:flac); write(io, "after"); raw = take!(io)
        @test raw[7:end-5] == one
    end
    @testset "files" begin
        mktempdir() do dir
            p = joinpath(dir, "a.flac"); write_audio(p, x, 44100; bits=24)
            @test read(p) == one && readdir(dir) == ["a.flac"]
            @test_throws ArgumentError write_audio(p, x, 44100; bits=24)
            write_audio(p, x[1:10, :], 44100; bits=24, overwrite=true); @test read_audio(p).samples == x[1:10, :]
            before = read(p)
            @test_throws ErrorException create_audio(w -> (write(w, x); error("stop")), p; samplerate=44100, channels=2, bits=24, overwrite=true)
            @test_throws ArgumentError create_audio(w -> write(w, x), p; samplerate=44100, channels=2, bits=24, overwrite=true, frames=5)
            @test read(p) == before && readdir(dir) == ["a.flac"]
            @test_throws ArgumentError write_audio(joinpath(dir, "a.mp3"), x, 44100; bits=24)
            write_audio(joinpath(dir, "a.mp3"), x, 44100; bits=24, format=:flac); @test audio_info(joinpath(dir, "a.mp3")).format == :flac
            @test_throws ArgumentError write_audio(dir, x, 44100; bits=24, format=:flac, overwrite=true); @test isdir(dir)
            i = audio_info(joinpath(dir, "a.mp3")); @test (i.samplerate, i.channels, i.bits, i.frames, length(i.md5)) == (44100, 2, 24, n, 32)
        end
    end
    @testset "wrong calls" begin
        w(y, rate=44100; kw...) = write_audio(IOBuffer(), y, rate; format=:flac, kw...)
        @test_throws ArgumentError w(Int32[40000, 1, 2]; bits=16)
        for bits in 4:32, v in (-top(bits) - 1, top(bits)); @test_throws ArgumentError w([v]; bits); end
        for bits in 4:32; v = [-top(bits), top(bits) - 1]; @test readbytes(ours(v, 44100, bits)).samples == reshape(v, :, 1); end
        @test_throws ArgumentError w([0.5, 0.1]; bits=16)
        @test_throws ArgumentError w([1, 2])
        for bits in (0, 3, 33); @test_throws ArgumentError w([0]; bits); end
        for rate in (0, -1, 2^20); @test_throws ArgumentError w([0], rate; bits=16); end
        @test_throws ArgumentError w(zeros(Int, 5, 9); bits=16); @test_throws ArgumentError w(zeros(Int, 5, 0); bits=16)
        for level in (-1, 9); @test_throws ArgumentError w([0]; bits=16, level); end
        @test_throws ArgumentError w([0]; bits=16, threads=0)
        @test_throws ArgumentError write_audio(IOBuffer(), [0], 44100; bits=16)
        @test_throws ArgumentError write_audio(IOBuffer(), [0], 44100; bits=16, format=:mp3)
        @test_throws DimensionMismatch create_audio(w -> write(w, zeros(Int, 5, 3)), IOBuffer(); format=:flac, bits=16, samplerate=44100, channels=2)
    end
    @testset "quantise" begin
        q = PureFLAC.quantise
        @test q([-1.0, 0.0, 0.5, prevfloat(1.0) - 1e-3], 16) == [-32768, 0, 16384, 32735] && eltype(q([0.1f0], 24)) == Int32
        @test_throws ArgumentError q([1.0], 16); @test q([1.0, -7.0], 16; clip=true) == [32767, -32768]
        @test_throws ArgumentError q([NaN], 16; clip=true); @test_throws ArgumentError q([0.0], 33)
        a = readbytes(one); @test q(float(a), 24) == a.samples && all(-1 .<= float(a) .< 1)
    end
    @testset "no allocation per FLAC frame" begin
        for level in (0, 5, 8)
            w = create_audio(IOBuffer(; sizehint=10^7); samplerate=44100, channels=2, bits=24, format=:flac, threads=1, level)
            block = x[1:4096*4, :]; write(w, block); go(w, b) = (for _ in 1:8; write(w, b); end); go(w, block)
            @test (@allocated go(w, block)) < 2000           # the seek table and output may grow
        end
    end
end
