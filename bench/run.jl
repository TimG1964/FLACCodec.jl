# Compare PureFLAC with libFLAC, and write docs/src/benchmarks.md. Run nothing else at the same time.
#     julia -t 4 bench/run.jl
# The first run installs the packages in bench/Project.toml and fetches the corpus (CC0 files of the FLAC decoder testbench).
using Pkg
Pkg.activate(@__DIR__; io=devnull); Pkg.develop(path=dirname(@__DIR__); io=devnull); Pkg.instantiate(; io=devnull)
using PureFLAC, FLAC_jll, Random, Printf, FileIO, Dates
import FLAC
include("../test/libflac.jl"); include("../test/fetch_official.jl")
const ROUNDS = 7
med(v) = sort(v)[end÷2+1]

"A generated signal: three tones with a moving level, and a little noise."
function generated(seconds, rate, bits)
    rng = Xoshiro(1); t = 1:seconds*rate; a = 2.0^(bits - 1) * 0.25
    hcat((round.(Int32, a .* (0.5 .+ 0.5 .* sin.(t ./ 30000)) .* (sin.(0.03c .* t) .+ 0.5 .* sin.(0.0871 .* t) .+ 0.3 .* sin.(0.21c .* t)) .+ 0.01a .* randn(rng, length(t))) for c in (1, 1.01))...)
end
function corpus()
    dir = fetch_official(); sub = readdir(joinpath(dir, "subset"); join=true)
    get(k) = (a = read_audio(only(filter(f -> startswith(basename(f), k), sub))); (a.samples[1:min(end, 20a.samplerate), :], a.samplerate, a.bits))
    ["music, 16-bit 44.1 kHz" => get.(["01", "10", "18", "24", "26"]), "music, 24-bit 96 kHz" => get.(["28", "29", "31"]),
        "generated, 16-bit 44.1 kHz" => [(generated(30, 44100, 16), 44100, 16)], "generated, 24-bit 96 kHz" => [(generated(15, 96000, 24), 96000, 24)]]
end
"Time two functions in alternating order. Returns both lists of seconds."
function race(f, g)
    f(); g(); a, b = Float64[], Float64[]
    for k in 1:ROUNDS
        GC.gc(false)
        isodd(k) ? (push!(a, @elapsed f()); push!(b, @elapsed g())) : (push!(b, @elapsed g()); push!(a, @elapsed f()))
    end
    a, b
end
encode(x, rate, bits, level; threads=1) = (io = IOBuffer(; sizehint=length(x) * bits ÷ 8); write_audio(io, x, rate; bits, level, threads, format=:flac); take!(io))
row(name, a, b) = @sprintf("| %s | %.1f (%.1f–%.1f) | %.1f (%.1f–%.1f) | %.2f |\n", name, 1e3med(a), 1e3minimum(a), 1e3maximum(a), 1e3med(b), 1e3minimum(b), 1e3maximum(b), med(a) / med(b))

function main()
    out = IOBuffer(); sets = corpus()
    print(out, """
    # Benchmarks

    Made by `julia -t 4 bench/run.jl` on $(today()). PureFLAC $(pkgversion(PureFLAC)), Julia $VERSION, libFLAC $(LibFLAC.version()) (`FLAC_jll` $(pkgversion(FLAC_jll))),
    $(strip(Sys.cpu_info()[1].model)), $(Sys.CPU_THREADS) hardware threads, $(Sys.KERNEL).

    Both codecs run in one process, on one thread, from memory to memory, checking or storing the same CRCs and MD5. They take turns to go
    first. Times are in milliseconds: the median of $ROUNDS runs, then the range. Below 1 in the last column means PureFLAC was faster.
    libFLAC is given samples already interleaved, as it needs; that is not counted. Compilation is left out, and given separately below. The music is the CC0 [FLAC decoder testbench](https://github.com/ietf-wg-cellar/flac-test-files).

    """)
    sizes = IOBuffer()
    for (name, files) in sets
        seconds = sum(size(x, 1) / r for (x, r, _) in files)
        print(out, "## ", uppercasefirst(name), "\n\n", @sprintf("%d file%s, %.0f seconds, stereo.\n\n", length(files), length(files) == 1 ? "" : "s", seconds), "| | PureFLAC | libFLAC | Ratio |\n|---|---|---|---|\n")
        flacs = [LibFLAC.encode(x, r, b; level=5) for (x, r, b) in files]; dims = [size(x) for (x, _, _) in files]
        a, b = race(() -> foreach(f -> read_audio(IOBuffer(f)), flacs), () -> foreach((f, d) -> LibFLAC.decode(f; frames=d[1], channels=d[2]), flacs, dims))
        print(out, row("Decode, with MD5", a, b))
        a, b = race(() -> foreach(f -> read_audio(IOBuffer(f); check=false), flacs), () -> foreach((f, d) -> LibFLAC.decode(f; frames=d[1], channels=d[2], md5=false), flacs, dims))
        print(out, row("Decode, no MD5", a, b))
        flat = [LibFLAC.interleave(x) for (x, _, _) in files]; pcm = sum(length(x) * b ÷ 8 for (x, _, b) in files)
        for level in (0, 5, 8)
            ours = theirs = 0
            a, b = race(() -> ours = sum(length(encode(x, r, b, level)) for (x, r, b) in files),
                () -> theirs = sum(length(LibFLAC.encode_interleaved(y, 2, r, b; level)) for (y, (_, r, b)) in zip(flat, files)))
            print(out, row("Encode, level $level", a, b))
            print(sizes, @sprintf("| %s, level %d | %.2f%% | %.2f%% | %+.2f%% |\n", name, level, 100ours / pcm, 100theirs / pcm, 100(ours / theirs - 1)))
        end
        x, r, bits = files[1]; rng = Xoshiro(3); at = rand(rng, 0:size(x, 1)-5000, 100); found = Int32[]; block = zeros(Int32, 4096, 2); file = flacs[1]
        a, b = race(() -> (empty!(found); open_audio(IOBuffer(file)) do s; for p in at; seek(s, p); read!(s, block); push!(found, block[1, 1]); end; end), () -> LibFLAC.seeks(file, at, 2))
        found == x[at.+1, 1] == LibFLAC.seeks(file, at, 2) || error("a seek went wrong")
        print(out, row("100 seeks in one file, reading a block after each", a, b))
        a, b = race(() -> for _ in 1:100; audio_info(IOBuffer(file)); end, () -> for _ in 1:100; LibFLAC.seeks(file, (), 2); end)
        print(out, row("Open 100 times and read the header", a, b), "\n")
    end
    print(out, "## Size\n\nAs a percentage of the PCM.\n\n| | PureFLAC | libFLAC | Difference |\n|---|---|---|---|\n", String(take!(sizes)), "\n")

    threaded = VersionNumber(LibFLAC.version()) >= v"1.5"
    print(out, "## Threads\n\nEncoding one minute at level 5. ", threaded ? "" : "This libFLAC has no threads: they came with 1.5. ", "Times as above.\n\n| Threads | PureFLAC | libFLAC | Ratio |\n|---|---|---|---|\n")
    x = generated(60, 44100, 16); y = LibFLAC.interleave(x)
    for t in unique([1, 2, Threads.nthreads()])
        a, b = race(() -> encode(x, 44100, 16, 5; threads=t), () -> LibFLAC.encode_interleaved(y, 2, 44100, 16; level=5, threads=threaded ? t : 1))
        print(out, row(string(t), a, b))
    end
    mktempdir() do dir
        p = joinpath(dir, "a.flac"); w = joinpath(dir, "a.wav"); q = joinpath(dir, "b.flac")
        write_audio(p, x, 44100; bits=16); write_audio(w, x, 44100; bits=16)
        times(f) = (f(); med([@elapsed f() for _ in 1:5]))
        print(out, "\n## From file to file or memory\n\nOne minute of generated 16-bit stereo, including reading and writing files, as users see it. The `flac` program's times include starting it.\n\n| | Time, ms |\n|---|---|\n")
        quiet(c) = run(pipeline(c; stdout=devnull, stderr=devnull))
        for (name, f) in ["`read_audio`" => () -> read_audio(p), "`flac -t`" => () -> quiet(`$(FLAC_jll.flac()) -t -s $p`), "FLAC.jl `load`" => () -> load(File{format"FLAC"}(p)),
            "`write_audio`, 1 thread" => () -> write_audio(q, x, 44100; bits=16, threads=1, overwrite=true), "`flac -5`" => () -> quiet(`$(FLAC_jll.flac()) -5 -f -s -o $q $w`)]
            t = try; @sprintf("%.0f", 1e3times(f)); catch e; "failed: " * first(split(sprint(showerror, e), '\n')); end
            print(out, "| ", name, " | ", t, " |\n")
        end
        print(out, "\n## Memory and first use\n\n")
        # In new processes, so that the peak and the compilation are seen.
        long = joinpath(dir, "long.flac"); create_audio(s -> foreach(_ -> write(s, x), 1:20), long; samplerate=44100, channels=2, bits=16)
        fresh(code) = readchomp(`$(Base.julia_cmd()) -t 1 --startup-file=no --project=$(@__DIR__) -e $code`)
        stream(f) = "using PureFLAC; f() = open_audio(r -> (b = zeros(Int32, 4096, 2); while read!(r, b) > 0; end), raw\"$f\"); print(round(Int, Sys.maxrss() / 2^20), \" \"); f(); print(round(Int, Sys.maxrss() / 2^20))"
        a, b = split(fresh(stream(p))), split(fresh(stream(long)))
        first_ = split(fresh("t = @elapsed using PureFLAC; a = @elapsed read_audio(raw\"$p\"); b = @elapsed read_audio(raw\"$p\"); print(round(Int, 1000t), ' ', round(Int, 1000a), ' ', round(Int, 1000b))"))
        alloc = (read_audio(p); @allocated read_audio(p)) / sizeof(x)
        print(out, "- Streaming through 1 minute took the process from $(a[1]) to $(a[2]) MB at its peak; through 20 minutes, from $(b[1]) to $(b[2]) MB.\n",
            @sprintf("- `read_audio` allocated %.2f times the size of the samples it returned.\n", alloc),
            "- In a new Julia process, `using PureFLAC` took $(first_[1]) ms, and the first `read_audio` of one minute $(first_[2]) ms. The second took $(first_[3]) ms.\n")
    end
    text = String(take!(out)); write(joinpath(@__DIR__, "..", "docs", "src", "benchmarks.md"), text); print(text)
end
main()
