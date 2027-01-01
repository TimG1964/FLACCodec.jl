# The two checksums of a FLAC frame: CRC-8 (polynomial 0x07) for its header, CRC-16 (0x8005) for all of it.

function crc_table(::Type{T}, poly::T) where {T}
    top = one(T) << (8sizeof(T) - 1)
    map(0:255) do i
        c = (i % T) << (8sizeof(T) - 8)
        for _ in 1:8
            c = c & top != 0 ? (c << 1) ⊻ poly : c << 1
        end
        c
    end
end

const CRC8 = Tuple(crc_table(UInt8, 0x07))

# CRC16[i, k] is the effect of byte i-1 when k-1 more bytes follow it, so that 8 bytes can be done at once.
const CRC16 = let t = Matrix{UInt16}(undef, 256, 8)
    t[:, 1] = crc_table(UInt16, 0x8005)
    for k in 2:8, i in 1:256
        c = t[i, k-1]
        t[i, k] = (c << 8) ⊻ t[(c>>8)+1, 1]
    end
    t
end

function crc8(buf::Vector{UInt8}, first::Int, last::Int)
    c = 0x00
    for i in first:last
        c = CRC8[(c⊻buf[i])+1]
    end
    return c
end

"CRC-16 of `buf[first:last]`, continuing from `c`."
function crc16(buf::Vector{UInt8}, first::Int, last::Int, c::UInt16=0x0000)
    checkbounds(buf, first:last)
    t = CRC16
    i = first
    GC.@preserve buf t begin
        p = pointer(buf)
        q = pointer(t)
        @inline at(byte, k) = unsafe_load(q, 256(k - 1) + (byte % UInt8) + 1)
        while i + 7 <= last
            v = ntoh(unsafe_load(Ptr{UInt64}(p + i - 1))) ⊻ (UInt64(c) << 48)
            c = at(v >> 56, 8) ⊻ at(v >> 48, 7) ⊻ at(v >> 40, 6) ⊻ at(v >> 32, 5) ⊻
                at(v >> 24, 4) ⊻ at(v >> 16, 3) ⊻ at(v >> 8, 2) ⊻ at(v, 1)
            i += 8
        end
        while i <= last
            c = (c << 8) ⊻ at((c >> 8) ⊻ unsafe_load(p, i), 1)
            i += 1
        end
    end
    return c
end
