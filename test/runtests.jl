# All:        julia --project -e 'using Pkg; Pkg.test()'        (ENV["FLACCODEC_TEST"] = "full" for the long suite)
# One group:  add test_args = ["frames"]; the groups are the names below.
include("util.jl")
println("Seed ", SEED, ", ", FULL ? "full" : "quick", " suite, ", Threads.nthreads(), " threads, libFLAC ", LibFLAC.version())
const GROUPS = ["frames", "damage", "streaming", "twoway", "writing", "wav", "metadata", "quality", "official", "ffmpeg"]
const FULLONLY = ["quality", "official", "ffmpeg"]
for g in (isempty(ARGS) ? filter(g -> FULL || !(g in FULLONLY), GROUPS) : ARGS)
    include(g * ".jl")
end
