# FLACCodec.jl

Read and write FLAC (RFC 9639) and WAV in pure Julia, bit for bit.

In these pages a *frame* is one sample for every channel, as in WAV. FLAC's own compressed units are called *FLAC frames*.

## Whole files

```jldoctest guide
julia> using FLACCodec

julia> io = IOBuffer();

julia> write_audio(io, Int32[1 -1; 2 -2; 3 -3], 44100; bits = 16, format = :flac)

julia> a = read_audio(seekstart(io))
Audio(3 frames, 2 channels, 44100 Hz, 16-bit)

julia> a.samples
3×2 Matrix{Int32}:
 1  -1
 2  -2
 3  -3

julia> a.report
No problems: 3 frames decoded, MD5 match
```

With a path, the format comes from the extension when writing, and from the content when reading:

```julia
a = read_audio("in.flac")
write_audio("out.wav", a)                 # with its tags
write_audio("out.flac", a; level = 8)     # throws if out.flac exists; see `overwrite`
```

## Samples are integers

A 24-bit sample is a whole number from -2^23 to 2^23-1, in an `Int32`. Conversions to and from floating point are separate steps:

```jldoctest guide
julia> x = float(a);           # divided by 2^15 here

julia> x[1, 1] == 1 / 2^15
true

julia> FLACCodec.quantise(x, 16) == a.samples
true
```

Float WAV files keep their own type, `Float32` or `Float64`. FLAC stores integers only, so writing floats to it throws, as does any sample
too large for `bits`:

```jldoctest guide
julia> write_audio(io, [40000], 44100; bits = 16, format = :flac)
ERROR: ArgumentError: a sample does not fit in 16 bits
[...]
```

## A piece at a time

```julia
open_audio("in.flac") do r
    create_audio("part.flac"; samplerate = r.samplerate, channels = r.channels, bits = r.bits) do w
        seek(r, 1_000_000)                # skips exactly 1,000,000 frames
        while !eof(r)
            write(w, read(r, 4096))
        end
    end
end
```

`read!(r, block)` reuses a matrix and allocates nothing. The source can be any `IO`. Only `seek` needs one that can seek.

## Tags and pictures

```jldoctest guide
julia> tags = FLACCodec.Tags("TITLE" => "Port na bPúcaí", "ARTIST" => "First");

julia> push!(tags, "Artist" => "Second");

julia> tags["artist"]
"First"

julia> FLACCodec.getall(tags, "ARTIST")
2-element Vector{String}:
 "First"
 "Second"
```

Pass them as `metadata = FLACCodec.Metadata(; tags)`. In WAV they are stored as ID3, with the basic ones in `LIST/INFO` too.

## Damaged files

The default is to throw an [`AudioFormatError`](@ref) at the first fault. [`verify`](@ref) describes all the faults instead.
`read_audio(file; damaged = :recover)` returns what could be decoded. Frames that were lost are silent, so the rest keeps its timing, and
`report.problems` says where they are.

A file whose encoder stored no MD5 is reported as `:not_stored`, never as a match. Its CRCs are still checked.
