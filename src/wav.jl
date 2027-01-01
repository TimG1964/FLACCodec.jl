# WAV, RF64 and BW64: integers of up to 32 bits and floats.

const MASKTAG = "WAVEFORMATEXTENSIBLE_CHANNEL_MASK"          # from RFC 9639, section 8.6.2
const DEFAULTMASK = (0x0004, 0x0003, 0x0007, 0x0033, 0x0607, 0x060f, 0x070f, 0x063f)
const PCM, IEEEFLOAT, EXTENSIBLE = 0x0001, 0x0003, 0xfffe
const SUBTYPE = UInt8[0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71]      # after the two bytes of the format code
const UNKNOWN32 = UInt64(0xffffffff)

struct WavFormat
    float::Bool
    channels::Int
    samplerate::Int
    width::Int                      # bytes per sample
    bits::Int                       # significant
    mask::Union{Nothing,UInt32}
end

function parse_fmt(v::Vector{UInt8}, offset, validbits)
    length(v) >= 16 || badformat("the WAV format chunk is too short", offset)
    c = Cursor(v, 0, offset)
    code, channels, rate, _, align, bits = takele!(c, 2), takele!(c, 2), takele!(c, 4), takele!(c, 4), takele!(c, 2), takele!(c, 2)
    valid, mask = bits, nothing
    if code == EXTENSIBLE
        length(v) >= 40 || badformat("the WAV format chunk is too short", offset)
        takele!(c, 2)
        valid = takele!(c, 2)
        mask = takele!(c, 4) % UInt32
        code = takele!(c, 2)
        field!(c, 14) == SUBTYPE || badformat("unsupported WAV format", offset)
        valid == 0 && (valid = bits)
        bits % 8 == 0 || badformat("the WAV format chunk contradicts itself", offset)
    end
    code in (PCM, IEEEFLOAT) || badformat("unsupported WAV format code $code; only integer and float samples are supported", offset)
    channels > 0 && rate > 0 && bits > 0 || badformat("the WAV format chunk has a zero in it", offset)
    rate <= typemax(Int32) || badformat("unsupported sample rate of $rate Hz", offset)
    width = cld(bits, 8)
    align == channels * width && valid <= bits || badformat("the WAV format chunk contradicts itself", offset)
    if code == IEEEFLOAT
        bits in (32, 64) || badformat("unsupported: $bits-bit float samples", offset)
        valid = bits
    else
        bits <= 32 || badformat("unsupported: $bits-bit integer samples", offset)
        validbits == :container && (valid = 8width)
        valid >= 4 || badformat("unsupported: $valid-bit samples; validbits = :container reads all the bits stored", offset)
    end
    align <= BUFBYTES ÷ 2 || badformat("unsupported: $channels channels", offset)
    return WavFormat(code == IEEEFLOAT, channels, rate, width, valid, mask)
end

mutable struct WavDecoder{T,I<:IO}
    const b::BitReader{I}
    const format::WavFormat
    const metadata::Metadata
    const problems::Union{Nothing,Vector{Problem}}
    const data::Int64               # position of the samples
    const frames::Int64             # typemax: unknown
    const block::Matrix{T}
    count::Int
    used::Int
    next::Int64
    missing::Int64                  # always 0 here
    ended::Bool
    spare::Bool                     # bits outside the declared depth were reported
    const padded::Bool              # an odd number of data bytes: another follows
    const tail::Bool                # chunks after the samples are still to be read
    md5status::Symbol
end

chunkname(v) = all(c -> 0x20 <= c <= 0x7e, v)

function WavDecoder(b::BitReader; validbits=:header, problems=nothing)
    note(reason, offset) = problems === nothing ? badformat(reason, offset) : (push!(problems, Problem(reason, offset, nothing)); nothing)
    start = byteoffset(b)
    large = !nextis(b, "RIFF")
    head = getbytes(b, 12)
    head[9:12] == b"WAVE" || badformat("a RIFF file, but not WAV", start)
    m = Metadata()
    info = UInt8[]
    format = nothing
    datasize64 = nothing
    while true
        at = byteoffset(b)
        have!(b, 64) || badformat("the WAV file has no data chunk", at)
        id = getbytes(b, 4)
        size = le(getbytes(b, 4)) % Int64
        if id == b"data"
            format === nothing && badformat("the WAV format chunk is missing", at)
            return WavDecoder(b, format, m, info, problems, note, large && size == UNKNOWN32 ? datasize64 : nothing, size)
        elseif id == b"ds64" && large
            v = getbytes(b, checked(size, at))
            length(v) >= 24 || badformat("the ds64 chunk is too short", at)
            n = le(view(v, 9:16))
            n <= typemax(Int64) || badformat("the size in the ds64 chunk is impossible", at)
            datasize64 = n % Int64
        elseif id == b"fmt "
            format = parse_fmt(getbytes(b, checked(size, at)), at + 8, validbits)
        else
            read_chunk!(m, info, b, id, size, at)
        end
        isodd(size) && skip_pad!(b)
    end
end
checked(size, at) = size < 1 << 28 ? size % Int : badformat("a WAV chunk is too large", at)
"Skip the zero after a chunk of odd size. Some programs leave it out."
skip_pad!(b) = have!(b, 8) && b.buf[(b.pos>>3)+1] == 0x00 && (b.pos += 8; true)
function read_chunk!(m, info, b, id, size, at)
    if id in (b"id3 ", b"ID3 ")
        read_id3!(m, getbytes(b, checked(size, at)))
    elseif id == b"LIST"
        append!(empty!(info), getbytes(b, checked(size, at)))      # used last, as ID3 is preferred
    else
        skipbytes!(b, size)
    end
end

function WavDecoder(b::BitReader, f::WavFormat, m, info, problems, note, size64, size32::Int64)
    data = byteoffset(b)
    step = f.channels * f.width
    size = something(size64, size32)
    unknown = size64 === nothing && size32 == UNKNOWN32
    total = sourcebytes(b)
    if size == 0 && have!(b, 64) && !chunkname(view(b.buf, (b.pos>>3)+1:(b.pos>>3)+4))
        note("the data chunk claims to be empty, but more bytes follow it", data)
        unknown = true
    end
    if total !== nothing && (unknown || size > total - data)
        unknown || note("the audio ends after $((total - data) ÷ step) of $(size ÷ step) frames", total)
        size, unknown = total - data, false
    end
    unknown || size % step == 0 || note("the data chunk ends part-way through a frame", data + size)
    tail = !unknown && total === nothing
    if total !== nothing                            # look for tags after the samples, then come back
        at = data + size + isodd(size)
        while at + 8 <= total
            gotobyte!(b, at)
            id = getbytes(b, 4)
            n = le(getbytes(b, 4)) % Int64
            at + 8 + n <= total && chunkname(id) || break
            read_chunk!(m, info, b, id, n, at)
            at += 8 + n + isodd(n)
        end
        gotobyte!(b, data)
    end
    tail || (read_info!(m, info); add_mask!(m, f))
    T = !f.float ? Int32 : f.width == 4 ? Float32 : Float64
    return WavDecoder{T,typeof(b.io)}(b, f, m, problems, data, unknown ? typemax(Int64) : size ÷ step,
        Matrix{T}(undef, clamp(BUFBYTES ÷ 2step, 1, 4096), f.channels), 0, 0, Int64(0), Int64(0), false, false, isodd(size), tail, :not_stored)
end
function add_mask!(m, f)
    f.mask === nothing && return
    f.channels <= 8 && f.mask == DEFAULTMASK[f.channels] && return
    haskey(m.tags, MASKTAG) || push!(m.tags, MASKTAG => "0x" * uppercase(string(f.mask; base=16)))
    return
end

function fault!(d::WavDecoder, reason, offset=nothing, frames=nothing)
    d.problems === nothing && badformat(reason, offset)
    push!(d.problems, Problem(reason, offset, frames))
    return nothing
end

function nextblock!(d::WavDecoder)
    d.ended && return false
    b, step = d.b, d.format.channels * d.format.width
    n = min(size(d.block, 1), d.frames - d.next) % Int
    if n > 0 && !have!(b, 8n * step)
        n = bitsleft(b) ÷ 8step
        if d.frames != typemax(Int64) && n == 0
            fault!(d, "the audio ends after $(d.next) of $(d.frames) frames", byteoffset(b), d.next:d.frames-1)
        elseif n == 0 && bitsleft(b) > 0
            fault!(d, "the audio ends part-way through a frame", byteoffset(b))
        end
    end
    if n == 0
        d.ended = true
        d.count = d.used = 0
        d.tail && d.next == d.frames && read_tail!(d)
        return false
    end
    spare = unpack!(d.block, b.buf, b.pos >> 3, n, d.format)
    if spare && !d.spare
        d.spare = true
        fault!(d, "bits outside the declared $(d.format.bits) are in use; validbits = :container keeps them", byteoffset(b))
    end
    b.pos += 8n * step
    d.count, d.used = n, 0
    d.next += n
    return true
end
"Read the tags after the samples, from a source that cannot seek."
function read_tail!(d::WavDecoder)
    b, info = d.b, UInt8[]
    d.padded && skip_pad!(b)
    try
        while have!(b, 64)
            at = byteoffset(b)
            id, size = getbytes(b, 4), le(getbytes(b, 4)) % Int64
            chunkname(id) || break
            read_chunk!(d.metadata, info, b, id, size, at)
            isodd(size) && skip_pad!(b)
        end
    catch e
        e isa AudioFormatError || rethrow()             # the audio is complete, so this is only lost tags
    end
    read_info!(d.metadata, info)
    add_mask!(d.metadata, d.format)
    return
end

"Convert `n` frames from `buf` after byte `at`. Returns whether any bit outside the declared depth is set."
function unpack!(out::Matrix{T}, buf::Vector{UInt8}, at::Int, n::Int, f::WavFormat) where {T}
    checkbounds(buf, at+1:at+n*f.channels*f.width)
    spare = false
    for c in 1:f.channels
        from = at + (c - 1) * f.width
        step = f.channels * f.width
        spare |= f.width == 1 ? unpack!(out, buf, from, step, n, c, f.bits, Val(1)) : f.width == 2 ? unpack!(out, buf, from, step, n, c, f.bits, Val(2)) :
                 f.width == 3 ? unpack!(out, buf, from, step, n, c, f.bits, Val(3)) : f.width == 4 ? unpack!(out, buf, from, step, n, c, f.bits, Val(4)) :
                 unpack!(out, buf, from, step, n, c, f.bits, Val(8))
    end
    return spare
end
function unpack!(out::Matrix{Int32}, buf, from, step, n, c, bits, ::Val{B}) where {B}
    down = (32 - bits) & 31
    low = (UInt32(1) << down) - UInt32(1)
    any = UInt32(0)
    @inbounds for i in 1:n
        v = UInt32(0)
        for k in 1:B
            v |= (buf[from+k] % UInt32) << (8(4 - B + k - 1))
        end
        B == 1 && (v ⊻= 0x80000000)                # 8-bit samples are unsigned
        any |= v
        out[i, c] = (v % Int32) >> down
        from += step
    end
    return any & low != 0
end
function unpack!(out::Matrix{T}, buf, from, step, n, c, bits, ::Val{B}) where {T<:AbstractFloat,B}
    U = T == Float32 ? UInt32 : UInt64
    sizeof(T) == B || throw(ArgumentError("wrong sample size"))
    GC.@preserve buf for i in 1:n
        out[i, c] = reinterpret(T, ltoh(unsafe_load(Ptr{U}(pointer(buf, from + 1)))))
        from += step
    end
    return false
end

function deliver!(d::WavDecoder{T}, out::AbstractMatrix{T}, at::Int, n::Int) where {T}
    copyto!(view(out, at+1:at+n, :), view(d.block, d.used+1:d.used+n, :))
    return
end
function seekto!(d::WavDecoder, n::Int64)
    d.b.seekable || throw(ArgumentError("this source cannot seek"))
    gotobyte!(d.b, d.data + n * d.format.channels * d.format.width)
    d.count = d.used = 0
    d.next = n
    d.ended = false
    return
end

mutable struct WavEncoder{T,I<:IO}
    const io::I
    const seekable::Bool
    const format::WavFormat
    const extensible::Bool
    const declared::Union{Nothing,Int64}
    const start::Int64
    const info::Vector{UInt8}
    const id3::Vector{UInt8}
    const limit::UInt64             # larger sizes need RF64
    written::Int64
    bytes::Vector{UInt8}
end

function WavEncoder(io::IO; samplerate, channels, bits, sampletype, metadata, frames, limit=UNKNOWN32 - 1)
    float = sampletype != Int32
    if float
        bits in (nothing, 8sizeof(sampletype)) || throw(ArgumentError("$sampletype samples have $(8sizeof(sampletype)) bits, not $bits"))
        bits = 8sizeof(sampletype)
    end
    bits === nothing && throw(ArgumentError("bits is needed for integer samples"))
    float || 4 <= bits <= 32 || throw(ArgumentError("bits must be 4 to 32, not $bits"))
    width = cld(bits, 8)
    1 <= channels && channels * width <= BUFBYTES ÷ 2 && channels * width < 1 << 16 || throw(ArgumentError("WAV cannot be written with $channels channels"))
    1 <= samplerate <= typemax(Int32) || throw(ArgumentError("WAV cannot be written at $samplerate Hz"))
    frames === nothing || 0 <= frames <= typemax(Int64) ÷ 2(channels * width) || throw(ArgumentError("WAV cannot have $frames frames"))
    seekable = can_seek(io) && !(io isa IOBuffer && io.append)
    seekable || frames !== nothing || throw(ArgumentError("WAV to a stream that cannot seek needs the number of frames"))
    text = get(metadata.tags, MASKTAG, nothing)
    mask = text === nothing ? nothing : tryparse(UInt32, text)
    text === nothing || mask !== nothing || @warn "Ignored the tag $MASKTAG, which is not a number" text
    isempty(metadata.other) && metadata.cuesheet === nothing || @warn "WAV cannot store FLAC application data, unknown blocks or cue sheets; they were left out"
    extensible = channels > 2 || bits % 8 != 0 || mask !== nothing
    mask === nothing && (mask = channels <= 8 ? UInt32(DEFAULTMASK[channels]) : UInt32(0))
    d = WavEncoder{sampletype,typeof(io)}(io, seekable, WavFormat(float, channels, samplerate, width, bits, mask), extensible, frames,
        seekable ? Int64(position(io)) : Int64(0), info_bytes(metadata), id3_bytes(metadata), limit, Int64(0), UInt8[])
    write(io, wav_header(d, something(frames, Int64(0))))
    return d
end

"Everything before the samples. Its length does not depend on `frames`."
function wav_header(d::WavEncoder, frames::Int64)
    f = d.format
    step = f.channels * f.width
    data = UInt64(frames) * UInt64(step)
    body = IOBuffer()
    u2(x) = write(body, htol(x % UInt16))
    u4(x) = write(body, htol(x % UInt32))
    u8(x) = write(body, htol(x % UInt64))
    write(body, "fmt ")
    u4(d.extensible ? 40 : f.float ? 18 : 16)
    code = f.float ? IEEEFLOAT : PCM
    u2(d.extensible ? EXTENSIBLE : code)
    u2(f.channels)
    u4(f.samplerate)
    u4(Int64(f.samplerate) * step)
    u2(step)
    u2(8f.width)
    if d.extensible
        u2(22)
        u2(f.bits)
        u4(something(f.mask, UInt32(0)))
        u2(code)
        write(body, SUBTYPE)
    elseif f.float
        u2(0)
    end
    f.float && (write(body, "fact"); u4(4); u4(min(frames, UNKNOWN32)))
    if !isempty(d.info)
        write(body, "LIST")
        u4(length(d.info))
        write(body, d.info)
    end
    rest = take!(body)
    after = isodd(data) + (isempty(d.id3) ? 0 : 8 + length(d.id3) + isodd(length(d.id3)))
    # Room for the 64-bit sizes is kept if the length is not known yet, or needs them.
    sized(room) = UInt64(4 + room + length(rest) + 8) + data + UInt64(after)
    room = d.declared === nothing || sized(0) > d.limit ? 36 : 0
    riff = sized(room)
    large = riff > d.limit
    write(body, large ? "RF64" : "RIFF")
    u4(large ? UNKNOWN32 : riff)
    write(body, "WAVE")
    if large
        write(body, "ds64")
        u4(28)
        foreach(u8, (riff, data, frames))
        u4(0)
    elseif room > 0
        write(body, "JUNK")
        u4(28)
        write(body, zeros(UInt8, 28))
    end
    write(body, rest, "data")
    u4(large ? UNKNOWN32 : data)
    return take!(body)
end

add!(d::WavEncoder{Int32}, x::AbstractMatrix{<:Integer}) = fits(x, d.format.bits) ? put_samples!(d, x) :
                                                           throw(ArgumentError("a sample does not fit in $(d.format.bits) bits"))
add!(d::WavEncoder{T}, x::AbstractMatrix{T}) where {T<:AbstractFloat} = put_samples!(d, x)
add!(d::WavEncoder{Float64}, x::AbstractMatrix{Float32}) = put_samples!(d, x)
add!(::WavEncoder{T}, x::AbstractMatrix) where {T} = throw(ArgumentError("$(eltype(x)) samples cannot be stored exactly in a file of $T"))

function put_samples!(d::WavEncoder, x::AbstractMatrix)
    f = d.format
    step = f.channels * f.width
    chunk = max(1, 1 << 16 ÷ step)
    for from in 0:chunk:size(x, 1)-1
        n = min(chunk, size(x, 1) - from)
        length(d.bytes) < n * step + 8 && resize!(d.bytes, n * step + 8)
        pack_samples!(d, x, from, n)
        GC.@preserve d unsafe_write(d.io, pointer(d.bytes), (n * step) % UInt)
        d.written += n
    end
end
function pack_samples!(d::WavEncoder{Int32}, x, from, n)
    f, out = d.format, d.bytes
    up = 8f.width - f.bits
    flip = f.width == 1 ? 0x80 : 0x00
    at = 0
    @inbounds for i in from+1:from+n, c in 1:f.channels
        v = (x[i, c] % UInt32) << up
        for k in 1:f.width
            out[at+k] = ((v >> (8(k - 1))) % UInt8) ⊻ flip
        end
        at += f.width
    end
end
function pack_samples!(d::WavEncoder{T}, x, from, n) where {T<:AbstractFloat}
    U = T == Float32 ? UInt32 : UInt64
    out = d.bytes
    at = 0
    GC.@preserve out for i in from+1:from+n, c in 1:d.format.channels
        unsafe_store!(Ptr{U}(pointer(out, at + 1)), htol(reinterpret(U, T(x[i, c]))))
        at += sizeof(T)
    end
end

function finish!(d::WavEncoder)
    d.declared === nothing || d.written == d.declared || throw(ArgumentError("$(d.written) frames were written, but frames = $(d.declared)"))
    isodd(d.written * d.format.channels * d.format.width) && write(d.io, 0x00)
    if !isempty(d.id3)
        write(d.io, "id3 ", htol(UInt32(length(d.id3))), d.id3)
        isodd(length(d.id3)) && write(d.io, 0x00)
    end
    if d.declared === nothing
        stop = position(d.io)
        seek(d.io, d.start)
        write(d.io, wav_header(d, d.written))
        seek(d.io, stop)
    end
    return nothing
end
