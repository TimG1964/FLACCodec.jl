# Write docs/src/conformance.md: what FLACCodec does with each official file, next to libFLAC.
#     julia --project=<an environment with the packages in test/Project.toml> test/conformance.jl
include("util.jl"); include("fetch_official.jl")
const WHY = Dict("subset" => "Files any player may meet. All decode, and match their MD5.",
    "uncommon" => "Valid but rare. Changes of format part-way, and streams without a header, are not supported in 0.1. They give an error, never wrong audio.",
    "faulty" => "Damaged or contradictory files. Each gives correct audio or a clear error.")
open(joinpath(@__DIR__, "..", "docs", "src", "conformance.md"), "w") do io
    dir = fetch_official()
    print(io, """
    # Conformance

    Results for the [FLAC decoder testbench](https://github.com/ietf-wg-cellar/flac-test-files) at commit `$(COMMIT[1:10])`, made by
    `test/conformance.jl` with libFLAC $(LibFLAC.version()) as the reference. "Same" means every sample equals libFLAC's.

    "Recovered" is the result of `read_audio(file; damaged = :recover)`, which also warns and lists the problems.
    Files 01, 02 and 09 of `faulty` decode normally. Their headers give wrong block or frame sizes, or use one-sample blocks, and FLACCodec does not rely on either.
    """)
    for group in ("subset", "uncommon", "faulty")
        print(io, "\n## ", group, "\n\n", WHY[group], "\n\n| File | `read_audio` | Recovered |\n|---|---|---|\n")
        for (_, name) in filter(f -> startswith(f[2], group), official_list())
            p = joinpath(dir, split(name, '/')...); ref = LibFLAC.decode(read(p))
            say(a) = string(size(a.samples, 1), " frames, MD5 ", replace(string(a.report.md5), '_' => ' '), length(ref.formats) > 1 ? ", up to the change" : a.samples == ref.samples ? ", same" : "")
            r = outcome(() -> read_audio(p))
            again = r isa Audio ? "" : (q = quietly(() -> outcome(() -> read_audio(p; damaged=:recover))); q isa Audio ? say(q) : "No")
            print(io, "| ", splitext(basename(name))[1], " | ", r isa Audio ? say(r) : "Error: " * r, " | ", again, " |\n")
        end
    end
end
