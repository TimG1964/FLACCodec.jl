# Bit input from any stream, through a buffer of fixed size.

const BUFBYTES = 1 << 17
const PADBYTES = 16                 # zeros after the data, so that an 8-byte load near the end stays inside the buffer
const MAXFRAMEBYTES = 1 << 24       # STREAMINFO stores FLAC frame sizes in 24 bits

mutable struct BitReader{I<:IO}
    const io::I
    const buf::Vector{UInt8}
    const incoming::Vector{UInt8}
    stop::Int                       # bytes of data in buf
    pos::Int                        # the next bit, counting from 0 at the start of buf
    base::Int64                     # position in the source of buf[1]
    const origin::Int64             # where the source stood when opened
    const seekable::Bool
    ended::Bool                     # the source has no more bytes
    start::Int64                    # position in the source of the current FLAC frame
    crc::UInt16                     # of the frame's bytes that have left the buffer
    crcfrom::Int                    # first byte in buf (from 0) not yet in crc; -1 when no CRC is wanted
end
function BitReader(io::IO)
    s = can_seek(io)
    BitReader(io, zeros(UInt8, BUFBYTES + PADBYTES), Vector{UInt8}(undef, 1 << 16), 0, 0, Int64(0),
        s ? Int64(position(io)) : Int64(0), s, false, Int64(0), 0x0000, -1)
end

"Whether `seek` works on `io`. Pipes and sockets have no method for it, or throw."
can_seek(io::IO) = try
    seek(io, position(io))
    true
catch e
    e isa InterruptException && rethrow()
    false
end
can_seek(io::IOBuffer) = io.seekable

"Read up to `n` bytes that are ready, waiting for at least one. Zero means the end."
fill_some!(io::Union{IOStream,IOBuffer}, v, n) = Int(readbytes!(io, v, n))
function fill_some!(io::IO, v, n)
    eof(io) && return 0
    k = clamp(bytesavailable(io), 1, n)
    return Int(readbytes!(io, v, k))
end

byteoffset(b::BitReader) = b.base + (b.pos >> 3)
bitsleft(b::BitReader) = 8b.stop - b.pos

# Drop what has been used, then top the buffer up once.
function refill!(b::BitReader)
    b.ended && return false
    used = min(b.pos >> 3, b.stop)
    if b.crcfrom >= 0
        b.crc = crc16(b.buf, b.crcfrom + 1, used, b.crc)
        b.crcfrom = 0
        b.base + used - b.start > MAXFRAMEBYTES && badformat("a FLAC frame is longer than the format allows", b.start)
    end
    if used > 0
        copyto!(b.buf, 1, b.buf, used + 1, b.stop - used)
        b.stop -= used
        b.base += used
        b.pos -= 8used
    end
    room = min(BUFBYTES - b.stop, length(b.incoming))
    n = room > 0 ? fill_some!(b.io, b.incoming, room) : 0
    copyto!(b.buf, b.stop + 1, b.incoming, 1, n)
    b.stop += n
    fill!(view(b.buf, b.stop+1:b.stop+PADBYTES), 0x00)
    n == 0 && room > 0 && (b.ended = true)
    return n > 0
end

"Try to have `n` bits in the buffer. Returns whether they are there."
function have!(b::BitReader, n::Int)
    while bitsleft(b) < n
        refill!(b) || return false
    end
    return true
end
@noinline function need_slow!(b::BitReader, n::Int)
    have!(b, n) || badformat("the file ends too soon", b.base + b.stop)
    return nothing
end
@inline need!(b::BitReader, n::Int) = bitsleft(b) >= n ? nothing : need_slow!(b, n)

# The next 57 or more bits, at the top of a word. The position must be inside the data.
@inline function peek64(b::BitReader)
    buf = b.buf
    GC.@preserve buf ntoh(unsafe_load(Ptr{UInt64}(pointer(buf) + (b.pos >> 3)))) << (b.pos & 7)
end

@inline function getbits(b::BitReader, n::Int)      # 0 <= n <= 57
    n == 0 && return Int64(0)
    need!(b, n)
    v = (peek64(b) >> ((64 - n) & 63)) % Int64
    b.pos += n
    return v
end
@inline function getsigned(b::BitReader, n::Int)
    n == 0 && return Int64(0)
    need!(b, n)
    v = (peek64(b) % Int64) >> ((64 - n) & 63)
    b.pos += n
    return v
end

"Count zeros up to the next 1, which is also consumed."
function getunary(b::BitReader, limit::Int64)
    c = Int64(0)
    while true
        need!(b, 1)
        ready = min(57, bitsleft(b))
        z = leading_zeros(peek64(b))
        if z < ready
            b.pos += z + 1
            c += z
            c > limit && badformat("a coded value is too large", byteoffset(b))
            return c
        end
        b.pos += ready
        c += ready
        c > limit && badformat("a coded value is too large", byteoffset(b))
    end
end

"Copy the next `n` whole bytes to a new vector, which grows only as they arrive."
function getbytes(b::BitReader, n::Int)
    out = UInt8[]
    while length(out) < n
        need!(b, 8)
        k = min(n - length(out), b.stop - (b.pos >> 3))
        append!(out, view(b.buf, (b.pos>>3)+1:(b.pos>>3)+k))
        b.pos += 8k
    end
    return out
end
function skipbytes!(b::BitReader, n::Int64)
    while n > 0
        need!(b, 8)
        k = min(n, Int64(b.stop - (b.pos >> 3))) % Int
        b.pos += 8k
        n -= k
    end
end

"Whether the next bytes are `s`. Nothing is consumed."
function nextis(b::BitReader, s)
    have!(b, 8length(s)) || return false
    p = b.pos >> 3
    return all(i -> b.buf[p+i] == codeunit(s, i), 1:ncodeunits(s))
end

"Go to byte `at` of the source. Without a seekable source, go back no further than the buffer allows."
function gotobyte!(b::BitReader, at::Int64)
    b.crcfrom = -1
    if b.base <= at <= b.base + b.stop
        b.pos = 8 * ((at - b.base) % Int)
    elseif b.seekable
        seek(b.io, b.origin + at)
        b.stop = b.pos = 0
        b.base = at
        b.ended = false
        fill!(view(b.buf, 1:PADBYTES), 0x00)
    elseif at < b.base
        b.pos = 0
    else
        skipbytes!(b, at - byteoffset(b))
    end
    return nothing
end

"Length of the source in bytes from where it was opened, or `nothing`. Needs a seekable source."
function sourcebytes(b::BitReader)
    b.seekable || return nothing
    here = position(b.io)
    seekend(b.io)
    n = position(b.io)
    seek(b.io, here)
    return Int64(n) - b.origin
end

startframe!(b::BitReader) = (b.start = byteoffset(b); b.crc = 0x0000; b.crcfrom = b.pos >> 3; nothing)
function framecrc!(b::BitReader)            # of the bytes since startframe!
    c = crc16(b.buf, b.crcfrom + 1, b.pos >> 3, b.crc)
    b.crcfrom = -1
    return c
end
