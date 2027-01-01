# The official files, with what each should give. Needs test/fetch_official.jl to have been run.
include("fetch_official.jl")
# Files not listed here must decode, match any MD5, and equal libFLAC's output.
const EXPECTED = Dict(
    "uncommon/01" => "different sample rates part-way", "uncommon/02" => "different numbers of channels part-way", "uncommon/03" => "different numbers of channels part-way",
    "uncommon/04" => "different bit depths part-way", "uncommon/10" => "without its header", "uncommon/11" => "not a FLAC or WAV file",
    "faulty/03" => "different bit depths", "faulty/04" => "different numbers of channels", "faulty/05" => "runs past the 39842 frames",
    "faulty/06" => "no STREAMINFO", "faulty/07" => "not the first metadata block", "faulty/08" => "65536 samples", "faulty/10" => "runs past the end of its block",
    "faulty/11" => "invalid metadata block type")
# These recover everything when asked to.
const RECOVERED = ("faulty/03", "faulty/04", "faulty/05", "faulty/06", "faulty/07", "faulty/10")
@testset "official files" begin
    dir = fetch_official()
    for (_, name) in official_list()
        key = name[1:findfirst(' ', name)-1]; p = joinpath(dir, split(name, '/')...); ref = LibFLAC.decode(read(p))
        r = outcome(() -> read_audio(p))
        if haskey(EXPECTED, key)
            @test r isa String && occursin(EXPECTED[key], r)
            key in RECOVERED && @test quietly(() -> read_audio(p; damaged=:recover)).samples == ref.samples
        else
            @test r isa Audio && r.samples == ref.samples && r.report.md5 == :match && r.samplerate == ref.rate && r.bits == ref.bits
        end
    end
end
