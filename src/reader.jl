# The public reading functions, over a decoder for each format.
#
# A decoder fills a block at a time. It has `nextblock!`, `seekto!`, `deliver!`, and the fields count, used, next, missing,
# ended and problems.

"""
    FLACCodec.Report

- `ok::Bool`: no problem was found. This is `true` when no MD5 is stored, so check `md5` too if that matters.
- `md5::Symbol`: `:match`, `:mismatch`, `:not_stored`, or `:not_checked`.
- `frames::Int64`: frames decoded.
- `problems`: a vector, each with the `reason`, byte `offset`, and range of `frames` affected, where known.
"""
struct Report
    ok::Bool
    md5::Symbol
    frames::Int64
    problems::Vector{Problem}
end
Report() = Report(true, :not_checked, 0, Problem[])
function Base.show(io::IO, ::MIME"text/plain", r::Report)
    print(io, r.ok ? "No problems" : "Damaged", ": ", r.frames, " frames decoded, MD5 ", replace(string(r.md5), '_' => ' '))
    foreach(p -> print(io, "\n  ", p), r.problems)
end

"""
    Audio{T}

Decoded audio. Fields:

- `samples::Matrix{T}`: frames × channels. `T` is `Int32` for integer audio. For float WAV it is `Float32` or `Float64`.
- `samplerate::Int`: in Hz.
- `bits::Int`: significant bits per sample, 4 to 32 for integers. For float audio, 32 or 64.
- `metadata::FLACCodec.Metadata`
- `report::FLACCodec.Report`: what was checked when the audio was read.

Integers are signed and right-justified: a 24-bit sample is in `-2^23:2^23-1`. 8-bit WAV, which is stored unsigned, is
shifted to `-128:127`.

`float(a)` returns a `Matrix{Float64}`. Integers are divided by `2^(bits-1)`, giving values in [-1, 1). Float samples keep
their values, which may lie outside that range.
"""
struct Audio{T<:Union{Int32,Float32,Float64}}
    samples::Matrix{T}
    samplerate::Int
    bits::Int
    metadata::Metadata
    report::Report
end
Base.float(a::Audio{Int32}) = a.samples .* exp2(1 - a.bits)
Base.float(a::Audio) = Float64.(a.samples)
Base.show(io::IO, a::Audio) = print(io, "Audio(", size(a.samples, 1), " frames, ", size(a.samples, 2), " channels, ",
    a.samplerate, " Hz, ", a.bits, "-bit", eltype(a.samples) <: AbstractFloat ? " float)" : ")")

"""
    FLACCodec.AudioInfo

What [`audio_info`](@ref) returns.
"""
struct AudioInfo
    format::Symbol
    samplerate::Int
    channels::Int
    bits::Int
    sampletype::DataType
    frames::Union{Nothing,Int64}
    md5::Union{Nothing,String}
    metadata::Metadata
end
function Base.show(io::IO, ::MIME"text/plain", i::AudioInfo)
    print(io, uppercase(string(i.format)), ": ", i.samplerate, " Hz, ", i.channels, " channels, ", i.bits, "-bit",
        i.sampletype <: AbstractFloat ? " float, " : ", ", something(i.frames, "unknown number of"), " frames, MD5 ",
        something(i.md5, "not stored"), ", ", i.metadata)
end

"""
    FLACCodec.AudioReader

Made by [`open_audio`](@ref).
"""
mutable struct AudioReader{T,D}
    const decoder::D
    const format::Symbol
    const samplerate::Int
    const channels::Int
    const bits::Int
    const sampletype::Type{T}
    const frames::Union{Nothing,Int64}
    const metadata::Metadata
    const owned::Union{Nothing,IO}
    open::Bool
end
Base.show(io::IO, r::AudioReader) = print(io, "AudioReader(", r.format, ", ", r.samplerate, " Hz, ", r.channels, " channels, ",
    r.bits, "-bit, ", something(r.frames, "unknown number of"), " frames)")

function AudioReader(d::FlacDecoder, owned)
    i = d.info
    AudioReader(d, :flac, i.samplerate, i.channels, i.bits, Int32, i.frames == 0 ? nothing : i.frames, d.metadata, owned, true)
end
AudioReader(d::WavDecoder{T}, owned) where {T} = AudioReader(d, :wav, d.format.samplerate, d.format.channels, d.format.bits, T,
    d.frames == typemax(Int64) ? nothing : d.frames, d.metadata, owned, true)

function make_reader(io::IO, owned; check, validbits=:header, problems=nothing)
    validbits in (:header, :container) || throw(ArgumentError("validbits must be :header or :container"))
    b = BitReader(io)
    if recognise!(b) == :flac
        return AudioReader(FlacDecoder(b; check, problems), owned)
    else
        return AudioReader(WavDecoder(b; validbits, problems), owned)
    end
end
"Move to the start of the FLAC or WAV data, and say which it is."
function recognise!(b::BitReader)
    skip_id3!(b)
    nextis(b, "fLaC") && return :flac
    any(s -> nextis(b, s), ("RIFF", "RF64", "BW64")) && return :wav
    nextis(b, "OggS") && badformat("Ogg files, including Ogg FLAC, are not supported", byteoffset(b))
    peek_header(b) isa FrameHeader && badformat("unsupported: a FLAC stream without its header", byteoffset(b))
    badformat("not a FLAC or WAV file", byteoffset(b))
end
function make_reader(path::AbstractString, ::Nothing; kw...)
    io = open(path, "r"; lock=false)
    try
        return make_reader(io, io; kw...)
    catch
        close(io)
        rethrow()
    end
end
const Source = Union{AbstractString,IO}

"""
    open_audio(f, source; check = true, validbits = :header)
    open_audio(source; kw...) -> FLACCodec.AudioReader

Read audio in pieces, in memory that does not depend on its length. The first form closes the reader when `f` returns.

A reader `r` has `samplerate`, `channels`, `bits`, `sampletype`, `frames` (`nothing` if unknown), `format` and `metadata`.
Tags after the samples of a WAV are added only at the end if the source cannot seek.

- `read(r, n)`: the next `n` frames as a frames × channels matrix. It is shorter at the end, and has 0 rows after that.
- `read!(r, block)`: fill an existing matrix and return the number of frames read. Allocates nothing per call.
- `seek(r, n)`: make frame `n` the next to be read, counting from zero. `seek(r, 0)` is the start and `seek(r, r.frames)`
  the end. The source must be seekable; no seek table is needed. Outside that range it throws an `ArgumentError`.
- `position(r)`: the zero-based number of the next frame. `eof(r)`: whether the audio has ended.

CRCs are checked as FLAC frames are read. The MD5 covers the whole file, so it is checked only if everything is read in
order with no seek. A mismatch then throws from the `read` that reaches the end, after earlier blocks have been returned.
An `IO` is not closed.
"""
open_audio(source::Source; check::Bool=true, validbits::Symbol=:header) = make_reader(source, nothing; check, validbits)
function open_audio(f::Function, source::Source; kw...)
    r = open_audio(source; kw...)
    try
        return f(r)
    finally
        close(r)
    end
end

Base.isopen(r::AudioReader) = r.open
function Base.close(r::AudioReader)
    r.open = false
    r.owned === nothing || close(r.owned)
    return nothing
end
checkopen(r) = r.open || throw(ArgumentError("the reader is closed"))
Base.position(r::AudioReader) = (d = r.decoder; d.next - (d.count - d.used) - d.missing)
function Base.eof(r::AudioReader)
    checkopen(r)
    d = r.decoder
    return d.missing == 0 && d.used == d.count && !nextblock!(d)
end

"Read up to `n` frames into the rows of `out` after the first `at`. Returns how many."
function readinto!(r::AudioReader{T}, out::AbstractMatrix{T}, at::Int, n::Int) where {T}
    d = r.decoder
    got = 0
    while got < n
        if d.missing > 0
            k = min(d.missing, n - got) % Int
            out[at+got+1:at+got+k, :] .= zero(T)
            d.missing -= k
        elseif d.used < d.count
            k = min(d.count - d.used, n - got)
            deliver!(d, out, at + got, k)
            d.used += k
        else
            nextblock!(d) || break
            continue
        end
        got += k
    end
    return got
end
function deliver!(d::FlacDecoder, out::AbstractMatrix, at::Int, n::Int)
    for c in 1:d.info.channels
        x = d.buffers.channels[c]
        checkbounds(x, d.used+1:d.used+n)
        checkbounds(out, at+1:at+n, c)
        s = d.used
        @inbounds @simd for i in 1:n
            out[at+i, c] = x[s+i]
        end
    end
end

function Base.read!(r::AudioReader{T}, block::AbstractMatrix{T}) where {T}
    checkopen(r)
    Base.require_one_based_indexing(block)
    size(block, 2) == r.channels || throw(DimensionMismatch("the block has $(size(block, 2)) channels, the audio $(r.channels)"))
    return readinto!(r, block, 0, size(block, 1))
end
function Base.read(r::AudioReader{T}, n::Integer) where {T}
    checkopen(r)
    n >= 0 || throw(ArgumentError("the number of frames is negative"))
    # Don't trust a large n: the audio may be much shorter.
    step = 1 << 20
    out = Matrix{T}(undef, min(n, step) % Int, r.channels)
    got = readinto!(r, out, 0, size(out, 1))
    while got == size(out, 1) && got < n
        out = grow(out, got, min(Int64(n), 2Int64(got)) % Int)
        got += readinto!(r, out, got, size(out, 1) - got)
    end
    return got == size(out, 1) ? out : out[1:got, :]
end
function grow(x::Matrix{T}, used, rows) where {T}
    y = Matrix{T}(undef, rows, size(x, 2))
    for c in axes(x, 2)
        copyto!(y, (c - 1) * rows + 1, x, (c - 1) * size(x, 1) + 1, used)
    end
    return y
end
function Base.seek(r::AudioReader, n::Integer)
    checkopen(r)
    n >= 0 && (r.frames === nothing || n <= r.frames) || throw(ArgumentError("cannot seek to $n; the audio has $(something(r.frames, "an unknown number of")) frames"))
    seekto!(r.decoder, Int64(n))
    return r
end

"""
    read_audio(source; check = true, damaged = :throw, validbits = :header, maxbytes) -> Audio

Read all the audio in `source`, a path or a readable `IO`. FLAC and WAV (including RF64) are recognised by content, not by
name. An `IO` need not be seekable and is not closed. It may be read past the end of the audio.

- `check`: compare every FLAC CRC, and the MD5 if the file stores one.
- `damaged`: `:throw` raises an [`AudioFormatError`](@ref) at the first fault. `:recover` warns and returns what could be
  decoded. Lost stretches of known length become silence, so that later audio keeps its position. `a.report` lists them.
- `validbits`: a WAV can declare fewer significant bits than it stores. `:header` trusts the declaration, and throws if the
  spare bits are not zero, because dropping them would lose data. `:container` returns every stored bit.
- `maxbytes`: the most memory the samples may take. Larger audio throws; use [`open_audio`](@ref). The default is half the
  computer's memory, or 1 GiB on 32-bit Julia.

A FLAC stream whose sample rate, channels or bit depth change part-way is unsupported and throws.
"""
function read_audio(source::Source; check::Bool=true, damaged::Symbol=:throw, validbits::Symbol=:header, maxbytes::Integer=default_maxbytes())
    damaged in (:throw, :recover) || throw(ArgumentError("damaged must be :throw or :recover"))
    r = make_reader(source, nothing; check, validbits, problems=damaged == :recover ? Problem[] : nothing)
    try
        a = read_all(r, Int64(maxbytes))
        a.report.ok || @warn "The audio is damaged. See the report for what was lost." a.report.problems
        return a
    finally
        close(r)
    end
end
default_maxbytes() = Sys.WORD_SIZE == 32 ? Int64(1) << 30 : (Sys.total_memory() ÷ 2) % Int64
function read_all(r::AudioReader{T}, maxbytes::Int64) where {T}
    most = maxbytes ÷ (sizeof(T) * r.channels)
    toobig(n) = badformat("the audio needs more than the $maxbytes bytes allowed by maxbytes")
    total = something(r.frames, Int64(0))
    recovering = r.decoder.problems !== nothing
    total > most && !recovering && plausible(r, total) && toobig(total)
    # The length in the header may be false, so a large one must be in proportion to the file.
    rows = total > 0 && (total <= 1 << 20 || plausible(r, total)) ? min(total, most) : min(Int64(1) << 20, most)
    out = Matrix{T}(undef, rows % Int, r.channels)
    got = readinto!(r, out, 0, size(out, 1))
    while !eof(r)
        got >= most && toobig(got)
        got == size(out, 1) && (out = grow(out, got, min(most, max(2Int64(got), 4096)) % Int))
        got += readinto!(r, out, got, size(out, 1) - got)
    end
    got == size(out, 1) || (out = out[1:got, :])
    return Audio{T}(out, r.samplerate, r.bits, r.metadata, report(r.decoder, got))
end
function plausible(r, total)
    n = sourcebytes(r.decoder.b)
    return n !== nothing && total ÷ 16 <= n ÷ r.channels
end
function report(d, frames)
    p = something(d.problems, Problem[])
    return Report(isempty(p), d.md5status, frames, p)
end

"""
    audio_info(source) -> FLACCodec.AudioInfo

Read the header only. Fields: `format` (`:flac` or `:wav`), `samplerate`, `channels`, `bits`, `sampletype`, `frames`, `md5`
and `metadata`. `frames` and `md5` (hexadecimal) are `nothing` if the file does not store them. The audio is not checked.
"""
function audio_info(source::Source)
    open_audio(source; check=false) do r
        m = r.format == :flac && r.decoder.info.md5 != NO_MD5 ? bytes2hex(collect(r.decoder.info.md5)) : nothing
        AudioInfo(r.format, r.samplerate, r.channels, r.bits, r.sampletype, r.frames, m, r.metadata)
    end
end

"""
    verify(source) -> FLACCodec.Report

Decode all of `source` without keeping the samples, and check every CRC and the MD5. Damage is described in the result,
not thrown, so look at `ok`. A `source` that is not FLAC or WAV at all throws an [`AudioFormatError`](@ref).

WAV has no checksums. Only its structure and length can be checked.
"""
verify(path::AbstractString) = open(verify, path, "r"; lock=false)
function verify(io::IO)
    b = BitReader(io)
    kind = recognise!(b)
    problems = Problem[]
    try
        d = kind == :flac ? FlacDecoder(b; problems) : WavDecoder(b; problems)
        frames = Int64(0)
        while nextblock!(d)
            frames += d.count
            d.missing = 0
        end
        return report(d, frames)
    catch e
        e isa AudioFormatError || rethrow()
        push!(problems, Problem(e.reason, e.offset, nothing))       # the header is too damaged to go on
        return Report(false, :not_checked, 0, problems)
    end
end
