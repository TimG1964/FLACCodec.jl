# Bit output to a buffer that the caller has made large enough.

mutable struct BitWriter
    buf::Vector{UInt8}
    bytes::Int                      # complete bytes written
    acc::UInt64                     # its low `n` bits are still to be written; those above are old
    n::Int                          # always below 8 between calls
end
BitWriter() = BitWriter(UInt8[], 0, 0, 0)

function restart!(w::BitWriter, capacity::Int)
    length(w.buf) < capacity + 8 && resize!(w.buf, capacity + 8)
    w.bytes = w.n = 0
    return w
end

# `v` must be below 2^n, with n <= 56.
@inline function put!(w::BitWriter, v::UInt64, n::Int)
    buf = w.buf
    w.bytes + 8 <= length(buf) || throw(BoundsError(buf, w.bytes + 8))
    acc = (w.acc << (n & 63)) | v
    have = w.n + n
    GC.@preserve buf unsafe_store!(Ptr{UInt64}(pointer(buf) + w.bytes), hton(acc << (-have & 63)))
    w.bytes += have >> 3
    w.n = have & 7
    w.acc = acc
    return nothing
end
@inline putsigned!(w::BitWriter, v::Integer, n::Int) = put!(w, (v % UInt64) & ((UInt64(1) << n) - 1), n)
align!(w::BitWriter) = put!(w, UInt64(0), -w.n & 7)

"Write Rice codes with parameter `k` for `z[first:last]`."
function putrice!(w::BitWriter, z::Vector{UInt32}, first::Int, last::Int, k::Int)
    checkbounds(z, first:last)
    buf = w.buf
    bytes, acc, have = w.bytes, w.acc, w.n
    stop = UInt64(1) << (k & 63)
    i = first
    GC.@preserve buf z begin
        p = pointer(buf)
        room = length(buf) - 8
        while i <= last
            v = unsafe_load(pointer(z), i) % UInt64
            q = (v >> (k & 63)) % Int
            if q + 1 + k > 56 || bytes > room
                w.bytes, w.acc, w.n = bytes, acc, have
                for _ in 1:q÷32
                    put!(w, UInt64(0), 32)
                end
                put!(w, UInt64(1), q % 32 + 1)
                put!(w, v & (stop - 1), k)
                bytes, acc, have = w.bytes, w.acc, w.n
            else
                n = q + 1 + k
                acc = (acc << (n & 63)) | stop | (v & (stop - 1))
                have += n
                unsafe_store!(Ptr{UInt64}(p + bytes), hton(acc << (-have & 63)))
                bytes += have >> 3
                have &= 7
            end
            i += 1
        end
    end
    w.bytes, w.acc, w.n = bytes, acc, have
    return nothing
end
