# Decoding one FLAC frame (RFC 9639, section 9).

struct FrameHeader
    blocksize::Int
    samplerate::Int                 # 0: see STREAMINFO
    channels::Int
    coupling::Int                   # 0 none, 1 left/side, 2 side/right, 3 mid/side
    bits::Int                       # 0: see STREAMINFO
    number::Int64                   # of the frame, or of its first sample if variable
    variable::Bool
    bytes::Int
end

const RATES = (88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000)
const DEPTHS = (8, 12, 0, 16, 20, 24, 32)
const MAXHEADER = 16

"""
Parse the frame header at `buf[i]`, of which `n` bytes are present. Returns the header, or the reason it is invalid.
"""
function parse_header(buf::Vector{UInt8}, i::Int, n::Int)
    n >= 6 || return "the file ends too soon"
    buf[i] == 0xff && buf[i+1] & 0xfc == 0xf8 || return "expected the start of a FLAC frame"
    buf[i+1] & 0x02 == 0 || return "a reserved bit is set in a frame header"
    variable = buf[i+1] & 0x01 == 1
    bcode, rcode = buf[i+2] >> 4, buf[i+2] & 0x0f
    ccode, dcode = buf[i+3] >> 4, (buf[i+3] >> 1) & 0x07
    buf[i+3] & 0x01 == 0 || return "a reserved bit is set in a frame header"
    bcode == 0 && return "reserved block size code"
    rcode == 15 && return "invalid sample rate code"
    ccode > 10 && return "reserved channel code"
    dcode == 3 && return "reserved bit depth code"
    # The number is coded like UTF-8, in up to 7 bytes.
    p = i + 4
    lead = leading_ones(buf[p])
    (lead == 1 || lead == 8) && return "invalid frame number"
    extra = max(lead - 1, 0)
    extra == 6 && !variable && return "invalid frame number"
    tail = extra + (bcode == 6) + 2(bcode == 7) + (rcode == 12) + 2(rcode in (13, 14)) + 1
    n >= 5 + tail || return "the file ends too soon"
    number = Int64(buf[p] & (0xff >> (lead + 1)))
    for k in 1:extra
        buf[p+k] & 0xc0 == 0x80 || return "invalid frame number"
        number = number << 6 | (buf[p+k] & 0x3f)
    end
    p += extra + 1
    be16(q) = Int(buf[q]) << 8 | Int(buf[q+1])
    blocksize = bcode == 1 ? 192 : bcode <= 5 ? 576 << (bcode - 2) : bcode >= 8 ? 256 << (bcode - 8) :
                bcode == 6 ? Int(buf[p]) + 1 : be16(p) + 1
    p += (bcode == 6) + 2(bcode == 7)
    blocksize == 65536 && return "a block of 65536 samples is not allowed"
    samplerate = rcode == 0 ? 0 : rcode <= 11 ? RATES[rcode] : rcode == 12 ? 1000Int(buf[p]) : rcode == 13 ? be16(p) : 10be16(p)
    samplerate == 0 && rcode != 0 && return "invalid sample rate"
    p += (rcode == 12) + 2(rcode in (13, 14))
    crc8(buf, i, p - 1) == buf[p] || return "wrong CRC in a frame header"
    channels, coupling = ccode < 8 ? (ccode + 1, 0) : (2, ccode - 7)
    return FrameHeader(blocksize, samplerate, channels, coupling, dcode == 0 ? 0 : DEPTHS[dcode], number, variable, p - i + 1)
end

"The header at the reader's position, which does not move, or the reason there is none."
function peek_header(b::BitReader)
    have!(b, 8MAXHEADER)
    p = b.pos >> 3
    return parse_header(b.buf, p + 1, b.stop - p)
end

struct FrameBuffers
    channels::Vector{Vector{Int32}}
    wide::Vector{Int64}             # the side channel of 32-bit stereo has 33 bits
    coef::Vector{Int32}
end
FrameBuffers() = FrameBuffers(Vector{Int32}[], Int64[], zeros(Int32, 32))
function reserve!(f::FrameBuffers, channels, blocksize)
    while length(f.channels) < channels
        push!(f.channels, Int32[])
    end
    for c in 1:channels
        length(f.channels[c]) < blocksize && resize!(f.channels[c], blocksize)
    end
end

"Decode the frame whose header `h` was peeked. `bits` is its sample depth. Returns its samples in `f.channels`."
function decode_frame!(f::FrameBuffers, b::BitReader, h::FrameHeader, bits::Int, check::Bool)
    startframe!(b)
    b.pos += 8h.bytes
    n = h.blocksize
    reserve!(f, h.channels, n)
    side = h.coupling == 0 ? 0 : h.coupling == 2 ? 1 : 2
    wide = side > 0 && bits == 32
    wide && length(f.wide) < n && resize!(f.wide, n)
    for c in 1:h.channels
        if wide && c == side
            subframe!(f.wide, b, n, 33, f.coef)
        else
            subframe!(f.channels[c], b, n, bits + (c == side), f.coef)
        end
    end
    pad = -b.pos & 7
    getbits(b, pad) == 0 || badformat("the padding of a frame is not zero", b.start)
    got = framecrc!(b)
    want = getbits(b, 16)
    check && got != want && badformat("wrong CRC in a frame", b.start)
    if h.coupling > 0
        x, y = f.channels[1], f.channels[2]
        good = wide ? uncouple!(x, y, side == 1 ? f.wide : x, side == 2 ? f.wide : y, n, h.coupling, bits, Int64) :
               bits <= 28 ? uncouple!(x, y, x, y, n, h.coupling, bits, Int32) : uncouple!(x, y, x, y, n, h.coupling, bits, Int64)
        good || badformat("a sample is out of range", b.start)
    end
    return nothing
end

# Turn left/side, side/right or mid/side into left and right. `W` must hold two more bits than the samples.
function uncouple!(l, r, a, b, n, coupling, bits, ::Type{W}) where {W}
    half = one(W) << (bits - 1)
    bad = zero(W)
    GC.@preserve l r a b @inbounds if coupling == 1
        @simd ivdep for i in 1:n
            v = (a[i] % W) - (b[i] % W)
            bad |= v ⊻ (v >> (8sizeof(W) - 1))
            r[i] = v % Int32
        end
    elseif coupling == 2
        @simd ivdep for i in 1:n
            v = (a[i] % W) + (b[i] % W)
            bad |= v ⊻ (v >> (8sizeof(W) - 1))
            l[i] = v % Int32
        end
    else
        @simd ivdep for i in 1:n
            s = b[i] % W
            m = (a[i] % W) << 1 | (s & one(W))
            v, w = (m + s) >> 1, (m - s) >> 1
            bad |= (v ⊻ (v >> (8sizeof(W) - 1))) | (w ⊻ (w >> (8sizeof(W) - 1)))
            l[i] = v % Int32
            r[i] = w % Int32
        end
    end
    return bad < half              # each term was v or ~v, whichever is not negative
end

function subframe!(out::Vector{T}, b::BitReader, n::Int, bits::Int, coef::Vector{Int32}) where {T}
    at = b.start
    head = getbits(b, 8) % Int
    head & 0x80 == 0 || badformat("a reserved bit is set in a subframe", at)
    kind = head >> 1
    wasted = head & 1 == 1 ? getunary(b, Int64(bits)) % Int + 1 : 0
    bits -= wasted
    bits > 0 || badformat("a subframe has no bits left per sample", at)
    if kind == 0
        fill!(view(out, 1:n), getsigned(b, bits) % T)
    elseif kind == 1
        verbatim!(out, b, 1, n, bits)
    elseif 8 <= kind <= 12 || kind >= 32
        order = kind >= 32 ? kind - 31 : kind - 8
        order <= n || badformat("a predictor is longer than its block", at)
        verbatim!(out, b, 1, order, bits)
        if kind >= 32
            precision = getbits(b, 4) % Int + 1
            precision < 16 || badformat("invalid predictor precision", at)
            shift = getsigned(b, 5) % Int
            shift >= 0 || badformat("a predictor has a negative shift", at)
            for j in 1:order
                coef[j] = getsigned(b, precision) % Int32
            end
            residual!(out, b, n, order)
            # Sums need up to 33 + 15 + 5 bits. Where 32 would do, 32-bit sums were measured and were slower.
            good = lpc!(out, n, order, coef, shift, bits, Int64)
        else
            large = residual!(out, b, n, order)
            good = !large && bits + order <= 31 ? fixed!(out, n, order, bits, Int32) : fixed!(out, n, order, bits, Int64)
        end
        good || badformat("a sample is out of range", at)
    else
        badformat("reserved subframe type $kind", at)
    end
    if wasted > 0
        @inbounds @simd for i in 1:n
            out[i] <<= wasted
        end
    end
    return nothing
end

function verbatim!(out::Vector{T}, b, first, last, bits) where {T}
    for i in first:last
        out[i] = getsigned(b, bits) % T
    end
end

"Read the residual into `out[order+1:n]`. Returns whether any value might need more than 31 bits."
function residual!(out::Vector, b::BitReader, n::Int, order::Int)
    method = getbits(b, 2)
    method < 2 || badformat("reserved residual coding method", b.start)
    width = method == 0 ? 4 : 5
    porder = getbits(b, 4) % Int
    len = n >> porder
    (len << porder == n && len >= order) || badformat("invalid partition order", b.start)
    i = order + 1
    seen = UInt64(0)
    for p in 1:(1<<porder)
        count = p == 1 ? len - order : len
        k = getbits(b, width) % Int
        if k == (1 << width) - 1                     # not Rice coded: plain numbers
            w = getbits(b, 5) % Int
            verbatim!(out, b, i, i + count - 1, w)
            w > 30 && (seen |= UInt64(1) << 31)
        else
            seen |= rice!(out, b, i, count, k)
        end
        i += count
    end
    seen >> 32 == 0 || badformat("a residual is too large", b.start)
    return seen >> 30 != 0
end

@inline unzigzag(v::UInt64) = ((v >> 1) ⊻ -(v & 1)) % Int64

"Decode `count` Rice codes with parameter `k` into `out[i...]`. Returns all the coded values or-ed together."
function rice!(out::Vector{T}, b::BitReader, i::Int, count::Int, k::Int) where {T}
    checkbounds(out, i:i+count-1)
    seen = UInt64(0)
    last = i + count - 1
    limit = Int64(typemax(UInt32) >> k)
    buf = b.buf
    while i <= last
        # Codes up to 57 bits are read with one load each. This many fit in the buffer, whatever their lengths.
        sure = bitsleft(b) ÷ 57
        if sure < min(last - i + 1, 256) && !b.ended
            refill!(b)
            sure = bitsleft(b) ÷ 57
        end
        stop = min(last, i + sure - 1)
        pos = b.pos
        down = (63 - k) & 63
        GC.@preserve buf out begin
            p, q = pointer(buf), pointer(out)
            while i <= stop
                w = ntoh(unsafe_load(Ptr{UInt64}(p + (pos >> 3)))) << (pos & 7)
                z = leading_zeros(w)
                z + k >= 57 && break
                # The top bit is now the 1 that ends the zeros, worth 2^k after the shift.
                v = ((z % UInt64 - 1) << (k & 63)) + ((w << (z & 63)) >> down)
                pos += z + 1 + k
                seen |= v
                unsafe_store!(q, unzigzag(v) % T, i)
                i += 1
            end
        end
        b.pos = pos
        if i <= last && (i <= stop || sure == 0)      # a long code, or the last few bytes of the file
            v = (getunary(b, limit) % UInt64) << k | (getbits(b, k) % UInt64)
            seen |= v
            out[i] = unzigzag(v) % T
            i += 1
        end
    end
    return seen
end

# Each predictor works in place on warm-up samples followed by residuals, with sums in type `W`.
# They return whether every sample fitted `bits`. The first that does not is computed without overflow, so it is caught.

@inline outside(v::W) where {W} = v ⊻ (v >> (8sizeof(W) - 1))

function fixed!(out::Vector{T}, n::Int, order::Int, bits::Int, ::Type{W}) where {T,W}
    bad = zero(W)
    @inbounds if order == 0
        @simd for i in 1:n
            bad |= outside(out[i] % W)
        end
    elseif order == 1
        a = out[1] % W
        for i in 2:n
            a += out[i] % W
            bad |= outside(a)
            out[i] = a % T
        end
    elseif order == 2
        a = out[2] % W
        d = a - out[1] % W
        for i in 3:n
            d += out[i] % W
            a += d
            bad |= outside(a)
            out[i] = a % T
        end
    elseif order == 3
        x, y, a = out[1] % W, out[2] % W, out[3] % W
        d = a - y
        e = d - (y - x)
        for i in 4:n
            e += out[i] % W
            d += e
            a += d
            bad |= outside(a)
            out[i] = a % T
        end
    else
        w, x, y, a = out[1] % W, out[2] % W, out[3] % W, out[4] % W
        d = a - y
        e = d - (y - x)
        f = e - ((y - x) - (x - w))
        for i in 5:n
            f += out[i] % W
            e += f
            d += e
            a += d
            bad |= outside(a)
            out[i] = a % T
        end
    end
    return bad >> (bits - 1) == 0
end

function lpc!(out, n, order, coef, shift, bits, ::Type{W}) where {W}
    Base.Cartesian.@nif 13 d -> (order == d) d -> d <= 12 ? lpc_order!(out, n, coef, shift, bits, W, Val(d)) :
                                                 lpc_long!(out, n, order, coef, shift, bits, W)
end

@generated function lpc_order!(out::Vector{T}, n::Int, coef::Vector{Int32}, shift::Int, bits::Int, ::Type{W}, ::Val{N}) where {T,W,N}
    c = [Symbol(:c, j) for j in 1:N]
    load = [:($(c[j]) = coef[$j] % W) for j in 1:N]
    total = foldl((x, y) -> :($x + $y), [:($(c[j]) * (out[i-$j] % W)) for j in N:-1:1])
    quote
        bad = zero(W)
        shift &= 31
        @inbounds begin
            $(load...)
            for i in $N+1:n
                v = ($total >> shift) + out[i] % W
                bad |= outside(v)
                out[i] = v % T
            end
        end
        return bad >> (bits - 1) == 0
    end
end

function lpc_long!(out::Vector{T}, n::Int, order::Int, coef::Vector{Int32}, shift::Int, bits::Int, ::Type{W}) where {T,W}
    bad = zero(W)
    shift &= 31
    @inbounds for i in order+1:n
        s = zero(W)
        for j in 1:order
            s += (coef[j] % W) * (out[i-j] % W)
        end
        v = (s >> shift) + out[i] % W
        bad |= outside(v)
        out[i] = v % T
    end
    return bad >> (bits - 1) == 0
end
