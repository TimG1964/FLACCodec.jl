# FLACCodec.jl

[![CI][ci-img]][ci-url]
[![stable][docs-stable-img]][docs-stable-url]
[![dev][docs-dev-img]][docs-dev-url]
[![License][license-img]](LICENSE)

[ci-img]: https://img.shields.io/github/actions/workflow/status/TimG1964/FLACCodec.jl/CI.yml?branch=main&event=push&style=flat-square&logo=githubactions&logoColor=white&labelColor=475569&label=CI
[ci-url]: https://github.com/TimG1964/FLACCodec.jl/actions/workflows/CI.yml?query=branch%3Amain
[docs-stable-img]: https://img.shields.io/badge/docs-stable-16A34A?style=flat-square&logo=gitbook&logoColor=white&labelColor=475569
[docs-stable-url]: https://timg1964.github.io/FLACCodec.jl/stable
[docs-dev-img]: https://img.shields.io/badge/docs-dev-D97706?style=flat-square&logo=gitbook&logoColor=white&labelColor=475569
[docs-dev-url]: https://timg1964.github.io/FLACCodec.jl/dev
[license-img]: https://img.shields.io/badge/license-MIT-0284C7?style=flat-square&logo=readme&logoColor=white&labelColor=475569

Read and write [FLAC](https://www.rfc-editor.org/rfc/rfc9639.html) and WAV in pure Julia, bit for bit.

- Integer samples from 4 to 32 bits, exactly as stored. Nothing is rescaled, rounded or dithered unless you ask.
- Streaming in constant memory, with seeking to an exact sample.
- Tags, pictures, cue sheets and unknown metadata blocks are kept.
- Every checksum is checked by default, and damaged files give a clear error, or what can be recovered.
- No C library.

```julia
using FLACCodec

a = read_audio("in.flac")               # FLAC or WAV, recognised by content
a.samples                               # Matrix{Int32}, frames × channels
a.samplerate, a.bits                    # (44100, 24)
a.metadata.tags["artist"]
float(a)                                # Matrix{Float64} in [-1, 1)

write_audio("out.flac", a; level = 8)
write_audio("tone.wav", round.(Int32, 2^14 .* sinpi.(0.02 .* (0:47999))), 48000; bits = 16)

verify("in.flac").ok                    # decode, and check every CRC and the MD5

open_audio("long.flac") do r            # a piece at a time
    seek(r, 1_000_000)
    read(r, 4096)
end
```

## Install

Not registered yet. From GitHub:

```julia
using Pkg
Pkg.add(url = "https://github.com/TimG1964/FLACCodec.jl")
```

Julia 1.10 or later.

## Which package?

| Use | When |
|---|---|
| FLACCodec.jl | You need exact integers, complete metadata, streaming, checks on damaged files, or no binary dependency |
| [FLAC.jl](https://github.com/JuliaIO/FLAC.jl) | You want libFLAC itself, or FLAC through FileIO's `load` and `save` |
| [LibSndFile.jl](https://github.com/JuliaAudio/LibSndFile.jl) | You need other formats too, such as Ogg Vorbis, or `SampledSignals` types |
| [WAV.jl](https://github.com/dancasimiro/WAV.jl) | You need only WAV, including A-law, μ-law, markers, or playing sound |

FLACCodec does not register itself with FileIO, which sends FLAC files to FLAC.jl. Use it directly, as above.

## Speed and size

On one thread of a 2012 desktop processor, decoding takes about 1.1 times as long as libFLAC. Encoding takes from 0.8 to 1.3 times as
long, depending on level and bit depth. Files are within 0.1% of libFLAC's size. Opening a file and seeking are 1.4 to 9 times slower,
though still below half a millisecond each. The full figures are in `docs/src/benchmarks.md`.

Encoded files are not byte-for-byte those of libFLAC. FLAC fixes how files are decoded, and leaves the encoder free to choose. The samples
are always identical.

## Limits of 0.1

- Not supported, with a clear error: Ogg FLAC, streams that change format part-way, and streams that start without a header.
- Metadata cannot be edited in place. Read the file and write it again.
- ID3 tags added around FLAC data by other programs are skipped, and not copied to new files.
- WAV: integers up to 32 bits and floats of 32 or 64. No compressed formats. Chunks other than tags are not kept.
- The FLAC encoder uses one block size per file, and not every refinement of libFLAC's slowest settings.

## Testing

`Pkg.test()` runs a quick suite. Set `ENV["FLACCODEC_TEST"] = "full"` for everything, which downloads the 210 MB official test files. Results
for each are in `docs/src/conformance.md`. libFLAC and FFmpeg are used in tests and benchmarks only.

## Licence

MIT. See `LICENSE`.
