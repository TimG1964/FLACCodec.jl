# Both directions against libFLAC, over formats, lengths, signals and levels.
using FLAC_jll: flac as flacprogram
"Reference to us, us to reference, and us to us. Returns a description of what failed, or nothing."
function disagreement(x, rate, bits, level)
    try
        r = LibFLAC.encode(x, rate, bits; level)
        a = readbytes(r)
        a.samples == x && a.bits == bits && a.samplerate == rate && a.report.md5 == :match || return "decoding libFLAC's file"
        o = ours(x, rate, bits; level)
        d = LibFLAC.decode(o)
        d.ok && (d.samples == x || isempty(x)) && (isempty(x) || (d.rate == rate && d.bits == bits)) || return "libFLAC decoding our file"
        b = readbytes(o)
        b.samples == x && b.bits == bits && b.samplerate == rate && b.report.md5 == :match || return "decoding our file"
    catch e
        e isa InterruptException && rethrow()
        return sprint(showerror, e)
    end
    return nothing
end
const TESTRATES = (1, 8000, 11025, 22050, 32000, 44100, 48000, 65535, 88200, 96000, 192000, 255000, 384000, 655350, 768000, 1048575)

@testset "two-way with libFLAC" begin
    rng = Xoshiro(SEED + 3)
    failed(why, details...) = (why === nothing || println("FAILED: ", why, ": ", details); why === nothing)
    @testset "every signal, $bits bits" for bits in (4, 5, 8, 12, 13, 16, 20, 24, 27, 31, 32)
        for ch in (1, 2, 5, 8), (name, x) in signals(rng, 5003, ch, bits), level in (FULL ? (0:8) : rand(rng, 0:8, 1))
            @test failed(disagreement(x, 44100, bits, level), name, ch, bits, level)
        end
    end
    @testset "lengths, level $level" for level in 0:8
        size = FLACCodec.LEVELS[level+1].blocksize
        for n in (0, 1, 2, 3, 4, 5, 8, 15, 16, 17, 31, 33, 191, 192, 193, 255, 256, 257, 576, size - 1, size, size + 1, 2size - 1, 2size, 2size + 1), ch in (1, 2)
            x = last(rand(rng, signals(rng, max(n, 1), ch, 16)))[1:n, :]
            @test failed(disagreement(x, 48000, 16, level), n, ch, level)
        end
    end
    @testset "sample rates" begin
        x = Dict(signals(rng, 300, 2, 16))["music"]
        for rate in TESTRATES; @test failed(disagreement(x, rate, 16, 5), rate); end
    end
    @testset "random settings" begin
        for k in 1:(FULL ? 3000 : 200)
            bits, ch, level = rand(rng, 4:32), rand(rng, 1:8), rand(rng, 0:8)
            name, x = rand(rng, signals(rng, rand(rng, 1:12_000), ch, bits))
            # Pieces of different signals joined, as real audio changes within a block.
            y = last(rand(rng, signals(rng, size(x, 1), ch, bits))); cut = rand(rng, 1:size(x, 1)); x[cut:end, :] = y[cut:end, :]
            @test failed(disagreement(x, rand(rng, TESTRATES), bits, level), k, name, size(x), bits, level)
        end
    end
    @testset "reference program accepts our files" begin
        mktempdir() do dir
            files = String[]
            for bits in (8, 12, 16, 20, 24, 32), ch in (1, 2, 6), n in (0, 1, 100, 50_000)
                p = joinpath(dir, "$bits-$ch-$n.flac"); push!(files, p)
                write_audio(p, last(signals(rng, max(n, 1), ch, bits)[8])[1:n, :], 48000; bits)
            end
            accepts(cmd) = (err = IOBuffer(); ok = success(pipeline(cmd; stdout=devnull, stderr=err)); ok || println(String(take!(err))); ok)
            # In FLAC a length of 0 means "unknown", so -w (warnings are errors) fails for any empty file, libFLAC's own included.
            empties = filter(endswith("-0.flac"), files)
            @test accepts(`$(flacprogram()) -t -w -s $(setdiff(files, empties))`)
            @test accepts(`$(flacprogram()) -t -s $empties`)
            write(joinpath(dir, "theirs.flac"), LibFLAC.encode(zeros(Int32, 0, 2), 48000, 16))
            @test !success(pipeline(`$(flacprogram()) -t -w -s $(joinpath(dir, "theirs.flac"))`; stderr=devnull))
        end
    end
end
