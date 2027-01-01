# PureFLAC.jl: proposed API for 0.1

Status: for review. Nothing here is implemented yet.

"Frame" below means one sample for every channel, as in WAV. FLAC's own compressed units are called "FLAC frames".

## Example

```julia
using PureFLAC

# Whole files
a = read_audio("in.flac")                    # FLAC or WAV, recognised by content
size(a.samples)                              # (frames, channels)
a.samplerate, a.bits                         # (44100, 24)
a.report.md5                                 # :match, or :not_stored
a.metadata.tags["artist"]                    # first value, any letter case
push!(a.metadata.tags, "ARTIST" => "Second artist")
write_audio("out.flac", a; level = 8)
write_audio("out.wav", a)                    # tags go too

# Your own samples
tone = round.(Int32, 2^22 .* sinpi.(2 * 440 / 48000 .* (0:47999)))
write_audio("tone.flac", tone, 48000; bits = 24)

# Processing in floating point: both conversions are explicit
x = float(a) .* 0.5                          # Matrix{Float64}
write_audio("quiet.flac", PureFLAC.quantise(x, a.bits), a.samplerate; bits = a.bits)

# Without decoding, and checking a file
audio_info("in.flac").frames
verify("in.flac").ok

# Long files, in constant memory
open_audio("in.flac") do r
    create_audio("part.flac"; samplerate = r.samplerate, channels = r.channels, bits = r.bits) do w
        seek(r, 1_000_000)                   # zero-based: skips exactly 1,000,000 frames
        while !eof(r)
            write(w, read(r, 4096))
        end
    end
end

# Bytes in memory, or any stream
io = IOBuffer()
write_audio(io, a; format = :flac)
b = read_audio(seekstart(io))

# A damaged file: take what can be decoded, and see what was lost
c = read_audio("damaged.flac"; damaged = :recover)
c.report.problems
```

## Exported names

`read_audio`, `write_audio`, `audio_info`, `verify`, `open_audio`, `create_audio`, `Audio`, `AudioFormatError`.
Everything else is public but needs the `PureFLAC.` prefix. Readers and writers use the `Base` functions `read`, `read!`,
`write`, `seek`, `position`, `eof` and `close`.

## Docstrings

```julia
"""
    Audio{T}

Decoded audio. Fields:

- `samples::Matrix{T}`: frames × channels. `T` is `Int32` for integer audio. For float WAV it is `Float32` or `Float64`.
- `samplerate::Int`: in Hz.
- `bits::Int`: significant bits per sample, 4 to 32 for integers. For float audio, 32 or 64.
- `metadata::PureFLAC.Metadata`
- `report::PureFLAC.Report`: what was checked when the audio was read.

Integers are signed and right-justified: a 24-bit sample is in `-2^23:2^23-1`. 8-bit WAV, which is stored unsigned, is
shifted to `-128:127`.

`float(a)` returns a `Matrix{Float64}`. Integers are divided by `2^(bits-1)`, giving values in [-1, 1). Float samples keep
their values, which may lie outside that range.
"""
struct Audio{T} end

"""
    read_audio(source; check = true, damaged = :throw, validbits = :header, maxbytes = Sys.total_memory() ÷ 2) -> Audio

Read all the audio in `source`, a path or a readable `IO`. FLAC and WAV (including RF64) are recognised by content, not by
name. An `IO` need not be seekable and is not closed. It may be read past the end of the audio.

- `check`: compare every FLAC CRC, and the MD5 if the file stores one.
- `damaged`: `:throw` raises an [`AudioFormatError`](@ref) at the first fault. `:recover` warns and returns what could be
  decoded. Lost stretches of known length become silence, so that later audio keeps its position. `a.report` lists them.
- `validbits`: a WAV can declare fewer significant bits than it stores. `:header` trusts the declaration, and throws if the
  spare bits are not zero, because dropping them would lose data. `:container` returns every stored bit.
- `maxbytes`: the most memory the samples may take. Larger audio throws; use [`open_audio`](@ref).

A FLAC stream whose sample rate, channels or bit depth change part-way is unsupported and throws.
"""
function read_audio end

"""
    write_audio(dest, audio::Audio; kw...)
    write_audio(dest, samples, samplerate; bits, metadata = Metadata(), kw...)

Write a whole FLAC or WAV file to `dest`, a path or a writable `IO`. Returns `nothing`.

`samples` is frames × channels, or a vector for mono. `bits` is required for integer samples. A value that does not fit
`bits` throws an `ArgumentError`. Float samples can be written only to WAV, which stores them unchanged; for FLAC, convert
them first with [`PureFLAC.quantise`](@ref).

- `format`: `:flac` or `:wav`. Taken from the extension of a path. Required for an `IO`.
- `level = 5`: FLAC compression from 0 (fastest) to 8 (smallest). Every level is lossless.
- `threads = Threads.nthreads()`: the most threads to encode with; 1 turns threading off. The output bytes are always the same.
- `overwrite = false`: whether an existing file may be replaced.

A path is written through a temporary file in the same folder, which is renamed on success. A failure leaves any existing
file as it was. FLAC takes up to 8 channels. A WAV too large for 32-bit sizes is written as RF64.
"""
function write_audio end

"""
    audio_info(source) -> PureFLAC.AudioInfo

Read the header only. Fields: `format` (`:flac` or `:wav`), `samplerate`, `channels`, `bits`, `sampletype`, `frames`, `md5`
and `metadata`. `frames` and `md5` (hexadecimal) are `nothing` if the file does not store them. The audio is not checked.
"""
function audio_info end

"""
    verify(source) -> PureFLAC.Report

Decode all of `source` without keeping the samples, and check every CRC and the MD5. Damage is described in the result,
not thrown, so look at `ok`. A `source` that is not FLAC or WAV at all throws an [`AudioFormatError`](@ref).

WAV has no checksums. Only its structure and length can be checked.
"""
function verify end

"""
    PureFLAC.Report

- `ok::Bool`: no problem was found. This is `true` when no MD5 is stored, so check `md5` too if that matters.
- `md5::Symbol`: `:match`, `:mismatch`, `:not_stored`, or `:not_checked`.
- `frames::Int64`: frames decoded.
- `problems`: a vector, each with the `reason`, byte `offset`, and range of `frames` affected, where known.
"""
struct Report end

"""
    open_audio(f, source; check = true, validbits = :header)
    open_audio(source; kw...) -> PureFLAC.AudioReader

Read audio in pieces, in memory that does not depend on its length. The first form closes the reader when `f` returns.

A reader `r` has `samplerate`, `channels`, `bits`, `sampletype`, `frames` (`nothing` if unknown), `format` and `metadata`.

- `read(r, n)`: the next `n` frames as a frames × channels matrix. It is shorter at the end, and has 0 rows after that.
- `read!(r, block)`: fill an existing matrix and return the number of frames read. Allocates nothing per call.
- `seek(r, n)`: make frame `n` the next to be read, counting from zero. `seek(r, 0)` is the start and `seek(r, r.frames)`
  the end. The source must be seekable; no seek table is needed. Outside that range it throws an `ArgumentError`.
- `position(r)`: the zero-based number of the next frame. `eof(r)`: whether the audio has ended.

CRCs are checked as FLAC frames are read. The MD5 covers the whole file, so it is checked only if everything is read in
order with no seek. A mismatch then throws from the `read` that reaches the end, after earlier blocks have been returned.
"""
function open_audio end

"""
    create_audio(f, dest; samplerate, channels, bits, kw...)
    create_audio(dest; kw...) -> PureFLAC.AudioWriter

Write audio in pieces with `write(w, block)`, where blocks are frames × channels and can have any length. Takes the
keywords of [`write_audio`](@ref), and:

- `sampletype = Int32`: `Float32` or `Float64` for float WAV, when `bits` is not needed.
- `frames = nothing`: the total, if known. Writing a different number throws on closing.

The file appears under its own name only when the writer closes normally. If `f` throws, it is discarded.

An unseekable `IO` cannot be corrected afterwards. FLAC written to one has no MD5, no seek table and no FLAC frame sizes,
and no length unless `frames` is given. WAV needs `frames`.
"""
function create_audio end

"""
    AudioFormatError <: Exception

The input is damaged, unsupported, or not audio. Fields: `reason::String`, and `offset`, the byte position from zero where
it was found, or `nothing`. This is the only exception caused by the content of an input.

Wrong calls, such as a value too large for `bits` or an existing file without `overwrite`, throw `ArgumentError`. Errors
from the operating system pass through unchanged.
"""
struct AudioFormatError <: Exception end

"""
    PureFLAC.quantise(x, bits; clip = false) -> Array{Int32}

Convert floats to integers: multiply by `2^(bits-1)` and round to nearest, with no dither. Values outside the range,
including exactly 1.0, throw an `ArgumentError`, or are limited to the range if `clip = true`. NaN always throws.
"""
function quantise end

"""
    PureFLAC.Metadata()

- `tags::Tags`
- `pictures::Vector{Picture}`: each has `type`, `mime`, `description`, `width`, `height`, `depth`, `colours` and `data`.
- `cuesheet::Union{Nothing, CueSheet}`
- `seektable::Vector{SeekPoint}`: as read. Ignored when writing; a new table is made.
- `vendor::String`: the program that wrote the file, as read. New files name PureFLAC and its version.
- `other::Vector{RawBlock}`: APPLICATION and unknown FLAC blocks, kept byte for byte. They cannot be stored in WAV, so
  writing them there warns.

For WAV, tags and pictures are read from ID3 and `LIST/INFO`, with ID3 preferred, and written to both where they fit. A
speaker layout in a WAV header becomes the tag `WAVEFORMATEXTENSIBLE_CHANNEL_MASK`, as RFC 9639 describes, and back.
ID3 tags around FLAC data are skipped. FLAC's own tags are used.
"""
struct Metadata end

"""
    PureFLAC.Tags

Ordered `name => value` pairs. Repeats and the original spelling are kept; names match in any letter case.

- `tags[name]`: the first value, or a `KeyError`. `get(tags, name, default)` and `haskey(tags, name)` also work.
- `PureFLAC.getall(tags, name)`: every value, as a vector.
- `tags[name] = value` or `= [values...]`: replace all values of `name`.
- `push!(tags, name => value)`: add one, keeping others. `delete!(tags, name)`: remove all of them.
- Iterating gives every pair in order.
"""
struct Tags end
```
