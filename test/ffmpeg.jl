# A second independent codec, FFmpeg, in both directions.
using FFMPEG_jll: ffmpeg
@testset "FFmpeg" begin
    rng = Xoshiro(SEED + 7)
    mktempdir() do dir
        flacfile, pcm = joinpath(dir, "a.flac"), joinpath(dir, "a.pcm")
        ff(args) = run(`$(ffmpeg()) -hide_banner -loglevel error -xerror -y $args`)
        for bits in (16, 24), ch in (1, 2, 6), (name, x) in signals(rng, 20_011, ch, bits)
            T = bits == 16 ? Int16 : Int32; up = 8sizeof(T) - bits; fmt = bits == 16 ? "s16le" : "s32le"
            write_audio(flacfile, x, 48000; bits, level=rand(rng, 0:8), overwrite=true)
            ff(["-i", flacfile, "-f", fmt, pcm])
            @test permutedims(reshape(reinterpret(T, read(pcm)), ch, :)) == x .<< up
            write(pcm, T.(permutedims(x)) .<< up)
            ff(["-f", fmt, "-ar", "48000", "-ac", string(ch), "-i", pcm, "-sample_fmt", bits == 16 ? "s16" : "s32", "-bits_per_raw_sample", string(bits), "-compression_level", string(rand(rng, 0:12)), flacfile])
            a = read_audio(flacfile); @test a.samples == x && a.bits == bits
        end
    end
end
