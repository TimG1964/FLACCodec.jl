# The public writing functions.

"""
    FLACCodec.AudioWriter

Made by [`create_audio`](@ref).
"""
mutable struct AudioWriter{E}
    const encoder::E
    const channels::Int
    const owned::Union{Nothing,IO}              # the temporary file
    const path::String
    const temporary::String
    const overwrite::Bool
    open::Bool
end

function pick_format(dest, format)
    if format === nothing
        dest isa IO && throw(ArgumentError("format = :flac or :wav is needed when writing to an IO"))
        ext = lowercase(splitext(dest)[2])
        format = ext == ".flac" ? :flac : ext in (".wav", ".wave") ? :wav : throw(ArgumentError("cannot tell the format of $(repr(dest)); give format = :flac or :wav"))
    end
    format in (:flac, :wav) || throw(ArgumentError("format must be :flac or :wav, not $(repr(format))"))
    return format
end

function make_encoder(io::IO, format; samplerate, channels, bits, sampletype, metadata, level, threads, frames, md5=NO_MD5)
    sampletype in (Int32, Float32, Float64) || throw(ArgumentError("sampletype must be Int32, Float32 or Float64"))
    if format == :flac
        sampletype == Int32 || throw(ArgumentError("FLAC stores integers only; convert the samples first, for example with FLACCodec.quantise"))
        bits === nothing && throw(ArgumentError("bits is needed for integer samples"))
        return FlacEncoder(io; samplerate=Int(samplerate), channels=Int(channels), bits=Int(bits), metadata, level, threads, frames, md5)
    end
    return WavEncoder(io; samplerate=Int(samplerate), channels=Int(channels), bits, sampletype, metadata, frames)
end

"""
    create_audio(f, dest; samplerate, channels, bits, kw...)
    create_audio(dest; kw...) -> FLACCodec.AudioWriter

Write audio in pieces with `write(w, block)`, where blocks are frames × channels and can have any length. Takes the
keywords of [`write_audio`](@ref), and:

- `sampletype = Int32`: `Float32` or `Float64` for float WAV, when `bits` is not needed.
- `frames = nothing`: the total, if known. Writing a different number throws on closing.

The file appears under its own name only when the writer closes normally. If `f` throws, it is discarded.

An unseekable `IO` cannot be corrected afterwards. FLAC written to one has no MD5, no seek table and no FLAC frame sizes,
and no length unless `frames` is given. WAV needs `frames`. Don't use a file opened for appending.
"""
function create_audio(dest::Source; samplerate::Integer, channels::Integer, bits::Union{Nothing,Integer}=nothing, sampletype::Type=Int32,
    metadata::Metadata=Metadata(), format::Union{Nothing,Symbol}=nothing, level::Integer=5, threads::Integer=Threads.nthreads(),
    frames::Union{Nothing,Integer}=nothing, overwrite::Bool=false, md5::NTuple{16,UInt8}=NO_MD5)
    format = pick_format(dest, format)
    settings = (; samplerate, channels, bits, sampletype, metadata, level, threads=Int(threads), frames=frames === nothing ? nothing : Int64(frames), md5)
    dest isa IO && return AudioWriter(make_encoder(dest, format; settings...), Int(channels), nothing, "", "", overwrite, true)
    path = abspath(dest)
    check_free(path, overwrite)
    temporary = tempname(dirname(path); cleanup=false) * ".part"
    io = open(temporary, "w+"; lock=false)
    try
        return AudioWriter(make_encoder(io, format; settings...), Int(channels), io, path, temporary, overwrite, true)
    catch
        close(io)
        rm(temporary; force=true)
        rethrow()
    end
end
function create_audio(f::Function, dest::Source; kw...)
    w = create_audio(dest; kw...)
    local value
    try
        value = f(w)
    catch
        discard(w)
        rethrow()
    end
    close(w)
    return value
end
check_free(path, overwrite) = isdir(path) ? throw(ArgumentError("$path is a folder")) :
                              ispath(path) && !overwrite ? throw(ArgumentError("$path already exists; use overwrite = true to replace it")) : nothing

Base.isopen(w::AudioWriter) = w.open
function Base.write(w::AudioWriter, block::AbstractMatrix{<:Real})
    w.open || throw(ArgumentError("the writer is closed"))
    Base.require_one_based_indexing(block)
    size(block, 2) == w.channels || throw(DimensionMismatch("the block has $(size(block, 2)) channels, the audio $(w.channels)"))
    add!(w.encoder, block)
    return size(block, 1)
end
function Base.write(w::AudioWriter, block::AbstractVector{<:Real})
    w.channels == 1 || throw(DimensionMismatch("a vector is one channel, but the audio has $(w.channels)"))
    return write(w, reshape(block, :, 1))
end
add!(::FlacEncoder, ::AbstractMatrix) = throw(ArgumentError("FLAC stores integers only; convert the samples first, for example with FLACCodec.quantise"))

"Finish the file and give it its name."
function Base.close(w::AudioWriter)
    w.open || return nothing
    try
        finish!(w.encoder)
        w.owned === nothing && (w.open = false; return nothing)
        close(w.owned)
        check_free(w.path, w.overwrite)
        Base.Filesystem.rename(w.temporary, w.path)
        w.open = false
    catch
        discard(w)
        rethrow()
    end
    return nothing
end
function discard(w::AudioWriter)
    w.open = false
    w.owned === nothing && return
    close(w.owned)
    rm(w.temporary; force=true)
    return
end

"""
    write_audio(dest, audio::Audio; kw...)
    write_audio(dest, samples, samplerate; bits, metadata = Metadata(), kw...)

Write a whole FLAC or WAV file to `dest`, a path or a writable `IO`. Returns `nothing`.

`samples` is frames × channels, or a vector for mono. `bits` is required for integer samples. A value that does not fit
`bits` throws an `ArgumentError`. Float samples can be written only to WAV, which stores them unchanged; for FLAC, convert
them first with [`FLACCodec.quantise`](@ref).

- `format`: `:flac` or `:wav`. Taken from the extension of a path. Required for an `IO`.
- `level = 5`: FLAC compression from 0 (fastest) to 8 (smallest). Every level is lossless.
- `threads = Threads.nthreads()`: the most threads to encode with; 1 turns threading off. The output does not depend on it.
- `overwrite = false`: whether an existing file may be replaced.

A path is written through a temporary file in the same folder, which is renamed on success. A failure leaves any existing
file as it was. FLAC takes up to 8 channels. A WAV too large for 32-bit sizes is written as RF64.
"""
function write_audio(dest::Source, samples::AbstractMatrix{<:Real}, samplerate::Integer; bits::Union{Nothing,Integer}=nothing,
    metadata::Metadata=Metadata(), format::Union{Nothing,Symbol}=nothing, kw...)
    Base.require_one_based_indexing(samples)
    format = pick_format(dest, format)
    T = eltype(samples) <: Integer ? Int32 : eltype(samples) <: Union{Float32,Float64} ? eltype(samples) :
        throw(ArgumentError("samples must be integers, Float32 or Float64, not $(eltype(samples))"))
    frames = size(samples, 1)
    go(d) = create_audio(w -> write(w, samples), d; samplerate, channels=size(samples, 2), bits, sampletype=T, metadata, format, frames, kw...)
    if dest isa IO && format == :flac && !can_seek(dest)
        whole = IOBuffer()                     # all of it is here, so its header can be complete
        go(whole)
        write(dest, take!(whole))
    else
        go(dest)
    end
    return nothing
end
write_audio(dest::Source, samples::AbstractVector{<:Real}, samplerate::Integer; kw...) = write_audio(dest, reshape(samples, :, 1), samplerate; kw...)
write_audio(dest::Source, a::Audio; bits::Integer=a.bits, metadata::Metadata=a.metadata, kw...) = write_audio(dest, a.samples, a.samplerate; bits, metadata, kw...)

"""
    FLACCodec.quantise(x, bits; clip = false) -> Array{Int32}

Convert floats to integers: multiply by `2^(bits-1)` and round to nearest, with no dither. Values outside the range,
including exactly 1.0, throw an `ArgumentError`, or are limited to the range if `clip = true`. NaN always throws.
"""
function quantise(x::AbstractArray{<:AbstractFloat}, bits::Integer; clip::Bool=false)
    4 <= bits <= 32 || throw(ArgumentError("bits must be 4 to 32, not $bits"))
    top = exp2(bits - 1)
    return map(x) do v
        r = round(Float64(v) * top)
        isnan(r) && throw(ArgumentError("a sample is NaN"))
        clip && (r = clamp(r, -top, top - 1))
        -top <= r < top || throw(ArgumentError("a sample of $v does not fit in $bits bits; use clip = true to limit it"))
        unsafe_trunc(Int32, r)
    end
end
