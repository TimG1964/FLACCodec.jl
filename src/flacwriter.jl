# Writing a FLAC stream: metadata, frames in batches, then the header's final values.

mutable struct FlacEncoder{I<:IO}
    const io::I
    const seekable::Bool
    const level::Level
    const samplerate::Int
    const channels::Int
    const bits::Int
    const declared::Union{Nothing,Int64}        # the total, if the caller gave it
    const md5given::NTuple{16,UInt8}
    const threads::Int
    const pending::Vector{Vector{Int32}}        # samples waiting, a vector per channel
    waiting::Int
    const encoders::Vector{Encoder}             # one per thread
    const outputs::Vector{BitWriter}            # one per FLAC frame in a batch
    written::Int64                              # samples per channel in finished FLAC frames
    number::Int64                               # of the next FLAC frame
    minframe::Int
    maxframe::Int
    const md5::MD5_CTX
    const pcm::Vector{UInt8}
    const start::Int64                          # position of "fLaC"
    const room::Int                             # places in the seek table
    const points::Vector{SeekPoint}
    interval::Int64                             # samples between seek points
    nextpoint::Int64
    offset::Int64                               # bytes of FLAC frames written
end

function FlacEncoder(io::IO; samplerate, channels, bits, metadata, level, threads, frames, md5=NO_MD5)
    1 <= channels <= 8 || throw(ArgumentError("FLAC takes 1 to 8 channels, not $channels"))
    4 <= bits <= 32 || throw(ArgumentError("FLAC takes 4 to 32 bits per sample, not $bits"))
    1 <= samplerate < 1 << 20 || throw(ArgumentError("FLAC takes sample rates of 1 to $(1 << 20 - 1) Hz, not $samplerate"))
    frames === nothing || 0 <= frames < Int64(1) << 36 || throw(ArgumentError("FLAC takes up to 2^36-1 frames, not $frames"))
    0 <= level <= 8 || throw(ArgumentError("level must be 0 to 8, not $level"))
    threads >= 1 || throw(ArgumentError("threads must be at least 1"))
    l = LEVELS[level+1]
    batch = threads == 1 ? 1 : 4threads
    s = can_seek(io) && !(io isa IOBuffer && io.append)
    interval = 10Int64(samplerate)
    room = !s ? 0 : frames === nothing ? 100 : min(cld(frames, interval), 30_000) % Int
    frames === nothing || (interval = max(interval, cld(frames, max(room, 1))))
    d = FlacEncoder(io, s, l, samplerate, channels, bits, frames, md5, threads, [Vector{Int32}(undef, batch * l.blocksize) for _ in 1:channels], 0,
        [Encoder(l, channels, bits, samplerate) for _ in 1:threads], [BitWriter() for _ in 1:batch], Int64(0), Int64(0), typemax(Int), 0,
        MD5_CTX(), UInt8[], s ? Int64(position(io)) : Int64(0), room, SeekPoint[], interval, Int64(0), Int64(0))
    write_metadata(d, metadata)
    return d
end

function streaminfo_block(d::FlacEncoder, frames, md5)
    w = restart!(BitWriter(), 64)
    put!(w, UInt64(d.level.blocksize), 16)
    put!(w, UInt64(d.level.blocksize), 16)
    small = 0 < d.maxframe < 1 << 24                       # else unknown
    put!(w, UInt64(small ? d.minframe : 0), 24)
    put!(w, UInt64(small ? d.maxframe : 0), 24)
    put!(w, UInt64(d.samplerate), 20)
    put!(w, UInt64(d.channels - 1), 3)
    put!(w, UInt64(d.bits - 1), 5)
    put!(w, UInt64(frames), 36)
    return [w.buf[1:w.bytes]; collect(md5)]
end
function seektable_block(d::FlacEncoder)
    out = IOBuffer()
    for i in 1:d.room
        p = i <= length(d.points) ? d.points[i] : nothing
        write(out, hton(p === nothing ? typemax(UInt64) : UInt64(p.sample)), hton(p === nothing ? UInt64(0) : UInt64(p.offset)),
            hton(p === nothing ? UInt16(0) : UInt16(p.frames)))
    end
    return take!(out)
end

function write_metadata(d::FlacEncoder, m::Metadata)
    blocks = Tuple{Int,Vector{UInt8}}[(STREAMINFO, streaminfo_block(d, something(d.declared, 0), d.md5given))]
    d.room > 0 && push!(blocks, (SEEKTABLE, seektable_block(d)))
    append!(blocks, blocks_of(m))
    for (type, data) in blocks
        length(data) < 1 << 24 || throw(ArgumentError("a metadata block of $(length(data)) bytes is too large for FLAC"))
    end
    write(d.io, "fLaC")
    for (i, (type, data)) in enumerate(blocks)
        write(d.io, hton(UInt32(i == length(blocks)) << 31 | UInt32(type) << 24 | UInt32(length(data))), data)
    end
    return nothing
end

"Whether every value fits in `bits`, signed."
function fits(x::AbstractArray{Int32}, bits)
    bits == 32 && return true
    half = Int32(1) << (bits - 1)
    bad = zero(Int32)
    @inbounds @simd for i in eachindex(x)
        bad |= outside(x[i])
    end
    return bad < half
end
fits(x::AbstractArray{<:Integer}, bits) = isempty(x) || ((lo, hi) = extrema(x); -Int64(2)^(bits - 1) <= lo && hi < Int64(2)^(bits - 1))

function add!(d::FlacEncoder, x::AbstractMatrix{<:Integer})
    fits(x, d.bits) || throw(ArgumentError("a sample does not fit in $(d.bits) bits"))
    n = size(x, 1)
    total = d.written + d.waiting + n
    total < Int64(1) << 36 || throw(ArgumentError("FLAC takes up to 2^36-1 frames"))
    done = 0
    while done < n
        k = min(length(d.pending[1]) - d.waiting, n - done)
        for c in 1:d.channels
            y = d.pending[c]
            at = d.waiting
            @inbounds @simd for i in 1:k
                y[at+i] = x[done+i, c] % Int32
            end
        end
        d.waiting += k
        done += k
        d.waiting == length(d.pending[1]) && flush_batch!(d)
    end
    return nothing
end

"Encode and write everything waiting."
function flush_batch!(d::FlacEncoder)
    n, size = d.waiting, d.level.blocksize
    n == 0 && return
    jobs = cld(n, size)
    encode(e, j) = encode_frame!(d.outputs[j], e, d.pending, d.channels, (j - 1) * size, min(size, n - (j - 1) * size), d.number + j - 1)
    if d.threads == 1 || jobs == 1
        hash!(d, n)
        for j in 1:jobs
            encode(d.encoders[1], j)
        end
    else
        next = Threads.Atomic{Int}(1)
        @sync begin
            Threads.@spawn hash!(d, n)
            for e in d.encoders
                Threads.@spawn while true
                    j = Threads.atomic_add!(next, 1)
                    j > jobs && break
                    encode(e, j)
                end
            end
        end
    end
    for j in 1:jobs
        w = d.outputs[j]
        len = min(size, n - (j - 1) * size)
        note_point!(d, len)
        GC.@preserve w unsafe_write(d.io, pointer(w.buf), w.bytes % UInt)
        d.offset += w.bytes
        d.written += len
        d.minframe = min(d.minframe, w.bytes)
        d.maxframe = max(d.maxframe, w.bytes)
    end
    d.number += jobs
    d.waiting = 0
    return nothing
end
function hash!(d::FlacEncoder, n)
    d.md5given == NO_MD5 || return
    update!(d.md5, d.pcm, pack!(d.pcm, d.pending, d.channels, 0, n, (d.bits + 7) ÷ 8))
    return
end

function note_point!(d::FlacEncoder, len)
    d.room > 0 && d.written + len > d.nextpoint || return
    if length(d.points) == d.room              # the audio is longer than expected: keep every other point
        deleteat!(d.points, 2:2:length(d.points))
        d.interval *= 2
        d.nextpoint = length(d.points) * d.interval
        d.written + len > d.nextpoint || return
    end
    push!(d.points, SeekPoint(d.written, d.offset, len))
    d.nextpoint = (d.written + len) ÷ d.interval * d.interval
    d.nextpoint < d.written + len && (d.nextpoint += d.interval)
    return
end

function finish!(d::FlacEncoder)
    flush_batch!(d)
    d.declared === nothing || d.written == d.declared || throw(ArgumentError("$(d.written) frames were written, but frames = $(d.declared)"))
    if d.seekable
        stop = position(d.io)
        md5 = d.md5given == NO_MD5 ? Tuple(digest!(d.md5)) : d.md5given
        seek(d.io, d.start + 8)
        write(d.io, streaminfo_block(d, d.written, md5))
        if d.room > 0
            skip(d.io, 4)
            write(d.io, seektable_block(d))
        end
        seek(d.io, stop)
    end
    return nothing
end
