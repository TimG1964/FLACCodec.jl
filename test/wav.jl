# WAV against hand-made files, libsndfile and WAV.jl.
import WAV
using libsndfile_jll: libsndfile
mutable struct SFInfo; frames::Int64; rate::Cint; channels::Cint; format::Cint; sections::Cint; seekable::Cint; end
function sndfile(f, path, mode, info)
    h = @ccall libsndfile.sf_open(path::Cstring, mode::Cint, info::Ref{SFInfo})::Ptr{Cvoid}
    h == C_NULL && error("libsndfile cannot open $path: ", unsafe_string(@ccall libsndfile.sf_strerror(C_NULL::Ptr{Cvoid})::Cstring))
    try; return f(h); finally; @ccall libsndfile.sf_close(h::Ptr{Cvoid})::Cint; end
end
"Samples as libsndfile gives them: integers left-justified in 32 bits, or floats."
function sndread(path, ::Type{T}) where {T}
    i = SFInfo(0, 0, 0, 0, 0, 0)
    sndfile(path, 0x10, i) do h
        x = Matrix{T}(undef, i.channels, i.frames)
        n = T == Int32 ? (@ccall libsndfile.sf_readf_int(h::Ptr{Cvoid}, x::Ptr{T}, i.frames::Int64)::Int64) : T == Float32 ?
            (@ccall libsndfile.sf_readf_float(h::Ptr{Cvoid}, x::Ptr{T}, i.frames::Int64)::Int64) : (@ccall libsndfile.sf_readf_double(h::Ptr{Cvoid}, x::Ptr{T}, i.frames::Int64)::Int64)
        @assert n == i.frames
        permutedims(x), Int(i.rate)
    end
end
function sndwrite(path, x::Matrix{T}, rate, format) where {T}
    y = permutedims(x); n = size(x, 1)
    sndfile(path, 0x20, SFInfo(0, rate, size(x, 2), format, 0, 0)) do h
        k = T == Int32 ? (@ccall libsndfile.sf_writef_int(h::Ptr{Cvoid}, y::Ptr{T}, n::Int64)::Int64) : T == Float32 ?
            (@ccall libsndfile.sf_writef_float(h::Ptr{Cvoid}, y::Ptr{T}, n::Int64)::Int64) : (@ccall libsndfile.sf_writef_double(h::Ptr{Cvoid}, y::Ptr{T}, n::Int64)::Int64)
        @assert k == n
    end
end
wavbytes(x, rate=44100; kw...) = (io = IOBuffer(); write_audio(io, x, rate; format=:wav, kw...); take!(io))

@testset "WAV" begin
    rng = Xoshiro(SEED + 5)
    wfails(bytes, reason; kw...) = (r = outcome(() -> readbytes(bytes; kw...)); r isa String && occursin(reason, r) || (@show r; false))
    d16 = chunk("data", le(Int16(1), Int16(-2), Int16(3), Int16(-4)))
    @testset "round trips, and libsndfile and WAV.jl agree" begin
        mktempdir() do dir
            p, q = joinpath(dir, "a.wav"), joinpath(dir, "b.wav")
            for bits in (4, 8, 12, 16, 20, 24, 32), ch in (1, 2, 3, 6), n in (0, 1, 501)
                x = signals(rng, max(n, 1), ch, bits)[6].second[1:n, :]; wavfile = wavbytes(x; bits); write(p, wavfile)
                a = readbytes(wavfile); @test a.samples == x && a.bits == bits && a.samplerate == 44100 && a.report.ok
                n > 0 && @test sndread(p, Int32) == (x .<< (32 - bits), 44100)
                if bits in (8, 16, 24, 32) && n > 0
                    y = WAV.wavread(p; format="native")[1]; @test (bits == 8 ? Int.(y) .- 128 : y) == x
                    sndwrite(q, x .<< (32 - bits), 44100, 0x010000 | Dict(8 => 5, 16 => 2, 24 => 3, 32 => 4)[bits])
                    b = read_audio(q); @test b.samples == x && b.bits == bits
                    sndwrite(q, x .<< (32 - bits), 44100, 0x130000 | Dict(8 => 5, 16 => 2, 24 => 3, 32 => 4)[bits])      # extensible
                    b = read_audio(q); @test b.samples == x && b.bits == bits
                end
            end
            for T in (Float32, Float64), ch in (1, 2, 4)
                x = randn(rng, T, 501, ch); x[1:5] .= T[Inf, -0.0, 1e-30, 1.5, prevfloat(T(1))]
                wavfile = wavbytes(x); write(p, wavfile); a = readbytes(wavfile)
                @test a isa Audio{T} && a.samples == x && a.bits == 8sizeof(T) && float(a) == x
                @test sndread(p, T)[1] == x && WAV.wavread(p; format="native")[1] == x
                sndwrite(q, x, 44100, 0x010000 | (T == Float32 ? 6 : 7)); @test read_audio(q).samples == x
            end
            x = signals(rng, 300, 2, 16)[8].second
            WAV.wavwrite(Int16.(x), q; Fs=44100, nbits=16, compression=WAV.WAVE_FORMAT_PCM); @test read_audio(q).samples == x
        end
        # NaN keeps its bits.
        x = reshape(reinterpret(Float32, UInt32[0x7fc00001, 0xffc12345]), :, 1); @test reinterpret(UInt32, readbytes(wavbytes(collect(x))).samples) == reinterpret(UInt32, collect(x))
    end
    @testset "depth inside a wider container" begin
        d(v...) = chunk("data", le(v...))
        @test readbytes(riff(fmt(1, 1, 20; ext=20, width=3), chunk("data", UInt8[0x10, 0, 0, 0xf0, 0xff, 0xff]))).samples == [1; -1;;]
        odd = riff(fmt(1, 1, 20; ext=20, width=3), chunk("data", UInt8[0x11, 0, 0, 0xf0, 0xff, 0xff]))
        @test wfails(odd, "validbits = :container")
        a = readbytes(odd; validbits=:container); @test a.samples == [17; -16;;] && a.bits == 24
        a = quietly(() -> readbytes(odd; damaged=:recover)); @test a.samples == [1; -1;;] && !a.report.ok
        @test readbytes(riff(fmt(1, 1, 12), d(Int16(16), Int16(-16)))).samples == [1; -1;;]       # 12 bits in a plain header
        @test readbytes(riff(fmt(1, 1, 24; ext=24, width=4), d(Int32(256), Int32(-512)))).samples == [1; -2;;]
        @test_throws ArgumentError readbytes(odd; validbits=:other)
    end
    @testset "chunks of every kind" begin
        want = reshape(Int32[1, 3, -2, -4], 2, 2); f = fmt(1, 2, 16)
        ok(b) = readbytes(b).samples == want && read_audio(Drip(Vector{UInt8}(b), 0)).samples == want
        @test ok(riff(f, d16))
        @test ok(riff(chunk("odd ", UInt8[1, 2, 3]), f, chunk("LIST", UInt8[1, 2, 3, 4, 5]), d16, chunk("junk", UInt8[9])))
        @test ok(riff(chunk("odd ", UInt8[1, 2, 3]; pad=false), f, d16))                # the pad byte was left out
        for size in (0, 5, Int64(2)^32 - 1); @test ok(riff(f, d16; size)); end                  # the RIFF size is not needed
        unknown = riff(f, chunk("data", d16[9:end]; len=Int64(2)^32 - 1)); @test ok(unknown)     # as written to a pipe
        @test wfails(riff(f, chunk("data", d16[9:end]; len=12)), "ends after 2 of 3 frames")
        @test quietly(() -> readbytes(riff(f, chunk("data", d16[9:end]; len=12)); damaged=:recover)).samples == want
        @test outcome(() -> read_audio(Drip(riff(f, chunk("data", d16[9:end]; len=12)), 0))) == "the audio ends after 2 of 3 frames"
        @test wfails(riff(f, chunk("data", d16[9:end-1])), "part-way through a frame")
        @test wfails(riff(f, chunk("data", d16[9:end]; len=0)), "claims to be empty")
        @test size(readbytes(riff(f, chunk("data", UInt8[]))).samples) == (0, 2)
        @test wfails(riff(d16), "format chunk is missing"); @test wfails(riff(f), "no data chunk")
        @test wfails(riff(fmt(7, 1, 8), d16), "unsupported WAV format code 7"); @test wfails(riff(fmt(1, 1, 64), d16), "64-bit integer"); @test wfails(riff(fmt(3, 1, 16), d16), "16-bit float")
        @test wfails(riff(fmt(1, 2, 16; rate=Int64(2)^32 - 1), d16), "unsupported sample rate"); @test wfails(riff(fmt(1, 0, 16), d16), "zero in it"); @test wfails(riff(fmt(1, 1, 16; width=3), d16), "contradicts")
        @test wfails([b"RIFF"; 1; 0; 0; 0; b"AVI "; zeros(UInt8, 50)], "not WAV")
    end
    @testset "RF64" begin
        ds(n, data) = chunk("ds64", le(UInt64(100), UInt64(data), UInt64(n), UInt32(0)))
        a = readbytes(riff(ds(2, 8), fmt(1, 2, 16), chunk("data", d16[9:end]; len=Int64(2)^32 - 1); id="RF64", size=Int64(2)^32 - 1)); @test a.samples == [1 -2; 3 -4]
        # Made small enough to test by lowering the limit at which the writer changes to RF64.
        x = signals(rng, 1001, 1, 24)[6].second; m = FLACCodec.Metadata(tags=FLACCodec.Tags("TITLE" => "t"))
        for frames in (nothing, Int64(1001)), limit in (2000, 10^6)
            io = IOBuffer(); e = FLACCodec.WavEncoder(io; samplerate=48000, channels=1, bits=24, sampletype=Int32, metadata=m, frames, limit); FLACCodec.add!(e, x); FLACCodec.finish!(e)
            raw = take!(io); @test raw[1:4] == (limit == 2000 ? b"RF64" : b"RIFF")
            a = readbytes(raw); @test a.samples == x && a.metadata.tags["title"] == "t"
            limit == 2000 && mktempdir(d -> (p = joinpath(d, "x.wav"); write(p, raw); @test sndread(p, Int32)[1] == x .<< 8))
        end
        # A 6 GB file that exists only as its header, with zeros after it.
        big = riff(ds(3 * Int64(10)^9, 6 * Int64(10)^9), fmt(1, 1, 16), chunk("data", UInt8[]; len=Int64(2)^32 - 1); id="RF64", size=Int64(2)^32 - 1)
        source() = Virtual(big, length(big) + 6 * Int64(10)^9, 0)
        @test audio_info(source()).frames == 3 * Int64(10)^9
        open_audio(source()) do r; seek(r, 3 * Int64(10)^9 - 5); @test size(read(r, 100)) == (5, 1) && eof(r); end
    end
    @testset "streaming" begin
        x = signals(rng, 30_000, 3, 24)[8].second; raw = wavbytes(x; bits=24, metadata=FLACCodec.Metadata(tags=FLACCodec.Tags("TITLE" => "t", "MOOD" => "calm")))
        @test open_audio(r -> walk(rng, r, x, 300), IOBuffer(raw))
        a = read_audio(Drip(raw, 0)); @test a.samples == x && a.metadata.tags["mood"] == "calm"
        io = IOBuffer(); create_audio(w -> (write(w, x[1:7, :]); write(w, x[8:end, :])), io; samplerate=44100, channels=3, bits=24, format=:wav); @test readbytes(take!(io)).samples == x
        p = Pipeish(IOBuffer()); write_audio(p, x, 44100; bits=24, format=:wav); @test readbytes(take!(p.out)).samples == x
        @test_throws ArgumentError create_audio(Pipeish(IOBuffer()); samplerate=44100, channels=3, bits=24, format=:wav)
    end
    @testset "wrong calls" begin
        @test_throws ArgumentError wavbytes([0.1f0]; bits=16); @test_throws ArgumentError wavbytes([1]); @test_throws ArgumentError wavbytes([40000]; bits=16)
        @test_throws ArgumentError create_audio(w -> write(w, [0.1]), IOBuffer(); samplerate=1, channels=1, sampletype=Float32, format=:wav)
        @test_throws ArgumentError create_audio(w -> write(w, [1]), IOBuffer(); samplerate=1, channels=1, sampletype=Float32, format=:wav)
        @test_throws ArgumentError create_audio(w -> write(w, [0.1]), IOBuffer(); samplerate=1, channels=1, bits=16, format=:wav)
        a = readbytes(wavbytes([0.1f0])); @test_throws ArgumentError write_audio(IOBuffer(), a; format=:flac)
    end
    @testset "damage" begin
        raw = wavbytes(signals(rng, 20, 2, 16)[6].second; bits=16, metadata=FLACCodec.Metadata(tags=FLACCodec.Tags("TITLE" => "t", "MOOD" => "x")))
        for n in 0:length(raw)-1; @test outcome(() -> readbytes(raw[1:n])) isa Union{String,Audio}; end
        for i in eachindex(raw), v in (0x00, 0x01, 0x7f, 0xff); q = copy(raw); q[i] = v; @test quietly(() -> (outcome(() -> readbytes(q)), outcome(() -> readbytes(q; damaged=:recover)), outcome(() -> read_audio(Drip(q, 0))))) isa Tuple; end
    end
end
