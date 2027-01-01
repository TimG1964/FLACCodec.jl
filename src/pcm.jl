# Interleaved little-endian PCM.

"""
Interleave `n` frames, after the first `skip`, from a vector per channel into `out`, `width` bytes per sample.
Returns the number of bytes.
"""
function pack!(out::Vector{UInt8}, x::Vector{Vector{Int32}}, channels::Int, skip::Int, n::Int, width::Int)
    bytes = n * channels * width
    length(out) < bytes + 4 && resize!(out, bytes + 4)      # room for the last 4-byte store
    for c in 1:channels
        checkbounds(x[c], skip+1:skip+n)
    end
    if width == 2 && channels == 2
        l, r = x[1], x[2]
        GC.@preserve out begin
            p = Ptr{UInt32}(pointer(out))
            @inbounds @simd ivdep for i in 1:n
                unsafe_store!(p, htol(((l[skip+i] % UInt32) & 0xffff) | (r[skip+i] % UInt32) << 16), i)
            end
        end
    elseif channels == 1
        pack_width!(out, (x[1],), skip, n, width)
    elseif channels == 2
        pack_width!(out, (x[1], x[2]), skip, n, width)
    else
        pack_any!(out, x, channels, skip, n, width)
    end
    return bytes
end
pack_width!(out, x, skip, n, width) = width == 1 ? pack_all!(out, x, skip, n, Val(1)) : width == 2 ? pack_all!(out, x, skip, n, Val(2)) :
                                      width == 3 ? pack_all!(out, x, skip, n, Val(3)) : pack_all!(out, x, skip, n, Val(4))
# In order, so that the spare high bytes of each store are overwritten by the next.
function pack_all!(out, x::Tuple, skip, n, ::Val{B}) where {B}
    GC.@preserve out begin
        p = pointer(out)
        @inbounds for i in 1:n
            for v in x
                unsafe_store!(Ptr{UInt32}(p), htol(v[skip+i] % UInt32))
                p += B
            end
        end
    end
end
function pack_any!(out, x, channels, skip, n, width)
    for c in 1:channels
        v = x[c]
        at = (c - 1) * width
        @inbounds for i in 1:n
            s = v[skip+i]
            for k in 1:width
                out[at+k] = (s >> (8(k - 1))) % UInt8
            end
            at += channels * width
        end
    end
end
