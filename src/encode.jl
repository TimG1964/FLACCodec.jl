# Encoding one FLAC frame.
#
# Samples are held as Float64. Predictor sums need at most 33 + 14 + 4 bits, so they are exact, and the arithmetic
# vectorises well at every bit depth.

struct Level
    blocksize::Int
    stereo::Symbol                  # :none, :guess (choose first, then encode) or :try (encode each way)
    order::Int                      # of the longest linear predictor; 0: fixed predictors only
    porder::Int                     # largest partition order
    parts::Int                      # predictors are also fitted to halves (2), and thirds (3), of the block
end
const LEVELS = (
    Level(1152, :none, 0, 3, 1), Level(1152, :guess, 0, 3, 1), Level(1152, :try, 0, 3, 1),
    Level(4096, :none, 6, 4, 1), Level(4096, :guess, 8, 4, 1), Level(4096, :try, 8, 5, 1),
    Level(4096, :try, 8, 6, 2), Level(4096, :try, 12, 6, 2), Level(4096, :try, 12, 6, 3))
const MAXORDER = 12
const MAXPORDER = 6

"One way to code a channel. The partition sums are a tree: those of order p are at 2^p:2^(p+1)-1."
mutable struct Coding
    kind::Symbol                    # :constant, :verbatim, :fixed or :lpc
    order::Int
    shift::Int
    precision::Int
    const coef::Vector{Int}
    const z::Vector{UInt32}         # zigzag residual; 1:order are not used
    const sums::Vector{UInt64}
    porder::Int
    bits::Float64                   # estimated size
end
Coding() = Coding(:constant, 0, 0, 0, zeros(Int, MAXORDER), UInt32[], zeros(UInt64, 2 << MAXPORDER), 0, 0.0)

"A channel, or the mid or side of two, with the best coding found so far."
mutable struct Track
    const x::Vector{Float64}
    bits::Int
    wasted::Int
    constant::Bool
    best::Coding
    trial::Coding
    abssums::NTuple{5,Float64}      # of the residuals of fixed predictors 0 to 4
end
Track() = Track(Float64[], 0, 0, false, Coding(), Coding(), ntuple(_ -> 0.0, 5))

"All the memory one thread needs to encode frames."
mutable struct Encoder
    const level::Level
    const bits::Int
    const samplerate::Int
    const tracks::Vector{Track}     # the channels, then mid and side
    const windows::Vector{Tuple{Int,Vector{Float64}}}      # first sample less one, and weights
    windowsize::Int
    const weighted::Vector{Float64}
    const autoc::Vector{Float64}
    const lpc::Matrix{Float64}      # column k: the predictor of order k
    const errors::Vector{Float64}
    const quantised::Vector{Int}
end
function Encoder(level::Level, channels, bits, samplerate)
    Encoder(level, bits, samplerate, [Track() for _ in 1:(channels == 2 && level.stereo != :none ? 4 : channels)], Tuple{Int,Vector{Float64}}[], 0,
        Float64[], zeros(MAXORDER + 1), zeros(MAXORDER, MAXORDER), zeros(MAXORDER), zeros(Int, MAXORDER))
end

atleast!(v::Vector, n) = length(v) < n ? resize!(v, n) : v

"Weights that taper to zero over a quarter of the length at each end (a Tukey window)."
function taper(n::Int)
    w = ones(n)
    k = n ÷ 4
    for i in 1:k
        w[i] = w[n+1-i] = 0.5 - 0.5cospi(i / (k + 1))
    end
    return w
end
function set_windows!(e::Encoder, n::Int)
    e.windowsize == n && return
    empty!(e.windows)
    for parts in 1:e.level.parts, p in 1:parts
        a, b = (p - 1) * n ÷ parts, p * n ÷ parts
        (parts == 1 || b - a > 8MAXORDER) && push!(e.windows, (a, taper(b - a)))
    end
    e.windowsize = n
    return
end

"Load `n` samples after the first `skip`, moving out any low bits that are always zero."
function load!(t::Track, src::Vector{Int32}, skip::Int, n::Int, bits::Int)
    checkbounds(src, skip+1:skip+n)
    first = src[skip+1]
    any, differ = zero(Int32), zero(Int32)
    @inbounds @simd for i in 1:n
        v = src[skip+i]
        any |= v
        differ |= v ⊻ first
    end
    t.constant = differ == 0
    t.wasted = any == 0 ? 0 : trailing_zeros(any)
    t.bits = bits - t.wasted
    x = atleast!(t.x, n)
    k = t.wasted & 31
    @inbounds @simd for i in 1:n
        x[i] = Float64(src[skip+i] >> k)
    end
    return t
end
function load_mid_side!(m::Track, s::Track, l::Vector{Int32}, r::Vector{Int32}, skip, n, bits)
    checkbounds(l, skip+1:skip+n)
    checkbounds(r, skip+1:skip+n)
    bits < 32 ? load_mid_side!(m, s, l, r, skip, n, bits, Int32) : load_mid_side!(m, s, l, r, skip, n, bits, Int64)
end
function load_mid_side!(m, s, l, r, skip, n, bits, ::Type{W}) where {W}
    a, b = (l[skip+1] % W), (r[skip+1] % W)
    m1, s1 = (a + b) >> 1, a - b
    anym = anys = difm = difs = zero(W)
    @inbounds @simd for i in 1:n
        a, b = (l[skip+i] % W), (r[skip+i] % W)
        mid, side = (a + b) >> 1, a - b
        anym |= mid
        anys |= side
        difm |= mid ⊻ m1
        difs |= side ⊻ s1
    end
    for (t, any, dif, depth) in ((m, anym, difm, bits), (s, anys, difs, bits + 1))
        t.constant = dif == 0
        t.wasted = any == 0 ? 0 : trailing_zeros(any)
        t.bits = depth - t.wasted
        atleast!(t.x, n)
    end
    x, y = m.x, s.x
    j, k = m.wasted & 63, s.wasted & 63
    @inbounds @simd for i in 1:n
        a, b = (l[skip+i] % W), (r[skip+i] % W)
        x[i] = Float64(((a + b) >> 1) >> j)
        y[i] = Float64((a - b) >> k)
    end
end

"Sizes of the residuals of the five fixed predictors. Sums of whole numbers, so exact."
function measure_fixed!(t::Track, n)
    x = t.x
    a0 = a1 = a2 = a3 = a4 = 0.0
    @inbounds @simd for i in 5:n
        p, q, r, s, u = x[i], x[i-1], x[i-2], x[i-3], x[i-4]
        a0 += abs(p)
        a1 += abs(p - q)
        a2 += abs(p - 2q + r)
        a3 += abs(p - 3q + 3r - s)
        a4 += abs(p - 4q + 6r - 4s + u)
    end
    t.abssums = (a0, a1, a2, a3, a4)
    return t
end
# Expected bits per sample of Rice-coded residuals with this mean size.
ricebits(mean) = mean < 0.25 ? 1 + 2mean : log2(mean) + 2.5
function guess(t::Track, n)
    t.constant && return 1.0
    n < 8 && return Float64(n * t.bits)
    return min(t.bits, ricebits(minimum(t.abssums) / (n - 4))) * n
end

const FIXED = ((), (1.0,), (2.0, -1.0), (3.0, -3.0, 1.0), (4.0, -6.0, 4.0, -1.0))

"""
Residuals of a predictor of order N, zigzag coded into `z`. Returns the largest size; if 2^31 or more, `z` is not valid.
"""
@generated function residual!(z::Vector{UInt32}, x::Vector{Float64}, n::Int, c::NTuple{N,Float64}) where {N}
    load = [:($(Symbol(:c, j)) = c[$j]) for j in 1:N]
    p = N == 0 ? 0.0 : foldl((a, b) -> :($a + $b), [:($(Symbol(:c, j)) * x[i-$j]) for j in 1:N])
    quote
        $(load...)
        checkbounds(z, 1:n)
        checkbounds(x, 1:n)
        top = 0.0
        @inbounds @simd ivdep for i in $(N + 1):n
            r = x[i] - floor($p)
            a = abs(r)
            top = ifelse(a > top, a, top)
            v = unsafe_trunc(Int32, r)
            z[i] = ((v << 1) ⊻ (v >> 31)) % UInt32
        end
        return top
    end
end
function residual!(k::Coding, x::Vector{Float64}, n::Int, c::Vector{Int})
    s = exp2(-k.shift)
    Base.Cartesian.@nif 12 d -> (k.order == d) d -> residual!(k.z, x, n, ntuple(j -> c[j] * s, Val(d)))
end

"Choose the partition order for the residual in `k.z`, and add up the size. Each partition has its own Rice parameter."
function partition!(k::Coding, n::Int, porder::Int)
    z, sums = k.z, k.sums
    while porder > 0 && (n & ((1 << porder) - 1) != 0 || n >> porder <= k.order)
        porder -= 1
    end
    len = n >> porder
    for p in 0:(1<<porder)-1
        s = UInt64(0)
        @inbounds @simd for i in (p == 0 ? k.order + 1 : p * len + 1):(p+1)*len
            s += z[i]
        end
        sums[(1<<porder)+p] = s
    end
    for i in (1<<porder)-1:-1:1
        sums[i] = sums[2i] + sums[2i+1]
    end
    best = Inf
    for order in porder:-1:0
        bits, top = 0.0, 0
        for p in 0:(1<<order)-1
            count = (n >> order) - (p == 0 ? k.order : 0)
            r = riceparameter(sums[(1<<order)+p], count)
            top = max(top, r)
            bits += ricesize(sums[(1<<order)+p], count, r) + 4
        end
        top > 14 && (bits += 1 << order)
        if bits < best
            best = bits
            k.porder = order
        end
    end
    return best
end
# The low bits of the values are taken to be evenly spread, so half a unit is lost on average by each shift.
@inline ricesize(sum::UInt64, count::Int, k::Int) = count * (k + 1) + max(0.0, Float64(sum) * exp2(-k) - 0.5count * (1 - exp2(-k)))
@inline function riceparameter(sum::UInt64, count::Int)
    sum <= count >> 1 && return 0
    k = max(0, 62 - leading_zeros(sum ÷ (count % UInt64) + 1))
    k = min(k, 29)
    return ricesize(sum, count, k + 1) < ricesize(sum, count, k) ? k + 1 : k
end

"Evaluate the coding in `t.trial`, and keep it if it is the smallest yet."
function consider!(t::Track, n::Int, c, porder::Int, extra::Int)
    k = t.trial
    top = c isa Tuple ? residual!(k.z, t.x, n, c) : residual!(k, t.x, n, c)
    top < 2147483647 || return
    k.bits = partition!(k, n, porder) + 14 + k.order * t.bits + extra
    if k.bits < t.best.bits
        t.best, t.trial = t.trial, t.best
    end
    return
end

function plan!(e::Encoder, t::Track, n::Int)
    b = t.best
    b.order = 0
    if t.constant
        b.kind = :constant
        b.bits = 8.0 + t.bits
        return
    end
    b.kind = :verbatim
    b.bits = 8.0 + n * t.bits
    atleast!(t.best.z, n)
    atleast!(t.trial.z, n)
    # The fixed predictor with the smallest residual.
    o = n > 8 ? argmin(t.abssums) - 1 : 0
    k = t.trial
    k.kind, k.order = :fixed, o
    Base.Cartesian.@nif 5 d -> (o == d - 1) d -> consider!(t, n, FIXED[d], e.level.porder, 0)
    maxorder = min(e.level.order, n ÷ 4)
    maxorder > 0 || return
    set_windows!(e, n)
    precision = clamp((8sizeof(n) - leading_zeros(n)) ÷ 2 + t.bits ÷ 2 - 2, 6, 15)
    for (skip, w) in e.windows
        autocorrelate!(e, t.x, skip, w, maxorder)
        orders = levinson!(e, maxorder)
        orders == 0 && continue
        o = best_order(e, length(w), orders, t.bits + precision, n)
        k = t.trial
        k.kind, k.order, k.precision = :lpc, o, precision
        quantise!(k, e.lpc, o, precision) || continue
        consider!(t, n, k.coef, e.level.porder, 9 + o * precision)
    end
    return
end

function autocorrelate!(e::Encoder, x, skip, w, maxorder)
    n = length(w)
    y = atleast!(e.weighted, n)
    checkbounds(x, skip+1:skip+n)
    @inbounds @simd for i in 1:n
        y[i] = x[skip+i] * w[i]
    end
    for lag in 0:maxorder
        s = 0.0
        @inbounds @simd for i in lag+1:n
            s += y[i] * y[i-lag]
        end
        e.autoc[lag+1] = s
    end
end

"Levinson-Durbin recursion. Fills `e.lpc` and `e.errors`, and returns how many orders are usable."
function levinson!(e::Encoder, maxorder)
    r, a, err = e.autoc, e.lpc, e.errors
    v = r[1]
    v > 0 || return 0
    for o in 1:maxorder
        k = r[o+1]
        for j in 1:o-1
            k -= a[j, o-1] * r[o-j+1]
        end
        k /= v
        a[o, o] = k
        for j in 1:o-1
            a[j, o] = a[j, o-1] - k * a[o-j, o-1]
        end
        v *= 1 - k^2
        v > 0 && isfinite(v) || return o - 1
        err[o] = v
    end
    return maxorder
end
# For residuals with a Laplace distribution, bits per sample go as half the log of the mean square error.
function best_order(e::Encoder, weight, orders, overhead, n)
    best, least = 1, Inf
    for o in 1:orders
        bits = max(0.0, 0.5log2(e.errors[o] / (0.7weight)) + 1) * (n - o) + o * overhead
        if bits < least
            best, least = o, bits
        end
    end
    return best
end

"Round the predictor to whole numbers, passing the error of each coefficient to the next."
function quantise!(k::Coding, lpc, o, precision)
    top = 0.0
    for j in 1:o
        top = max(top, abs(lpc[j, o]))
    end
    isfinite(top) && top > 0 || return false
    shift = precision - 2 - exponent(top)
    shift >= 0 || return false
    k.shift = min(shift, 15)
    limit = (1 << (precision - 1)) - 1
    err = 0.0
    for j in 1:o
        v = lpc[j, o] * exp2(k.shift) + err
        q = clamp(round(Int, v), -limit - 1, limit)
        err = v - q
        k.coef[j] = q
    end
    return true
end

function write_subframe!(w::BitWriter, t::Track, n::Int)
    k, x = t.best, t.x
    type = k.kind == :constant ? 0 : k.kind == :verbatim ? 1 : k.kind == :fixed ? 8 + k.order : 31 + k.order
    put!(w, UInt64(type << 1 | (t.wasted > 0)), 8)
    t.wasted > 0 && put!(w, UInt64(1), t.wasted)
    plain = k.kind == :constant ? 1 : k.kind == :verbatim ? n : k.order
    for i in 1:plain
        putsigned!(w, unsafe_trunc(Int64, x[i]), t.bits)
    end
    k.kind in (:constant, :verbatim) && return
    if k.kind == :lpc
        put!(w, UInt64(k.precision - 1), 4)
        put!(w, UInt64(k.shift), 5)
        for j in 1:k.order
            putsigned!(w, k.coef[j], k.precision)
        end
    end
    parts = 1 << k.porder
    len = n >> k.porder
    count(p) = len - (p == 0 ? k.order : 0)
    wide = false
    for p in 0:parts-1
        wide |= riceparameter(k.sums[parts+p], count(p)) > 14
    end
    put!(w, UInt64(wide), 2)
    put!(w, UInt64(k.porder), 4)
    for p in 0:parts-1
        r = riceparameter(k.sums[parts+p], count(p))
        put!(w, r % UInt64, wide ? 5 : 4)
        putrice!(w, k.z, p == 0 ? k.order + 1 : p * len + 1, (p + 1) * len, r)
    end
end

function put_header!(w::BitWriter, e::Encoder, n, code, number)
    put!(w, UInt64(0xfff8), 16)
    bcode = n == 192 ? 1 : something(findfirst(==(n), (576, 1152, 2304, 4608)), 0)
    bcode = n == 192 ? 1 : bcode > 0 ? bcode + 1 : ispow2(n) && 256 <= n <= 32768 ? trailing_zeros(n) : n <= 256 ? 6 : 7
    s = e.samplerate
    rcode = something(findfirst(==(s), RATES), s % 1000 == 0 && s <= 255_000 ? 12 : s <= 65535 ? 13 : s % 10 == 0 && s <= 655_350 ? 14 : 0)
    dcode = something(findfirst(==(e.bits), DEPTHS), 0)
    put!(w, UInt64(bcode << 4 | rcode), 8)
    put!(w, UInt64(code << 4 | dcode << 1), 8)
    if number < 0x80
        put!(w, number % UInt64, 8)
    else
        more = 1
        while number >= Int64(1) << (5more + 6)
            more += 1
        end
        put!(w, ((0xff << (7 - more)) & 0xff | number >> 6more) % UInt64, 8)
        for j in more-1:-1:0
            put!(w, (0x80 | (number >> 6j) & 0x3f) % UInt64, 8)
        end
    end
    bcode == 6 && put!(w, UInt64(n - 1), 8)
    bcode == 7 && put!(w, UInt64(n - 1), 16)
    rcode == 12 && put!(w, UInt64(s ÷ 1000), 8)
    rcode == 13 && put!(w, UInt64(s), 16)
    rcode == 14 && put!(w, UInt64(s ÷ 10), 16)
    put!(w, UInt64(crc8(w.buf, 1, w.bytes)), 8)
end

"Encode `n` frames of `x` (a vector per channel) after the first `skip`, as FLAC frame `number`, into `w`."
function encode_frame!(w::BitWriter, e::Encoder, x::Vector{Vector{Int32}}, channels::Int, skip::Int, n::Int, number::Int64)
    ts = e.tracks
    for c in 1:channels
        measure_fixed!(load!(ts[c], x[c], skip, n, e.bits), n)
    end
    code, a, b = channels - 1, 1, 2
    if channels == 2 && e.level.stereo != :none
        load_mid_side!(ts[3], ts[4], x[1], x[2], skip, n, e.bits)
        measure_fixed!(ts[3], n)
        measure_fixed!(ts[4], n)
        full = e.level.stereo == :try
        full && foreach(i -> plan!(e, ts[i], n), 1:4)
        size(i) = full ? ts[i].best.bits : guess(ts[i], n)
        l, r, m, s = size(1), size(2), size(3), size(4)
        _, way = findmin((l + r, l + s, s + r, m + s))
        code, a, b = ((1, 1, 2), (8, 1, 4), (9, 4, 2), (10, 3, 4))[way]
        full || (plan!(e, ts[a], n); plan!(e, ts[b], n))
    else
        foreach(c -> plan!(e, ts[c], n), 1:channels)
    end
    # Estimates can be a little low, but no coding chosen is larger than this.
    restart!(w, 64 + channels * (n * (e.bits + 3) ÷ 8 + 64))
    put_header!(w, e, n, code, number)
    if channels == 2
        write_subframe!(w, ts[a], n)
        write_subframe!(w, ts[b], n)
    else
        foreach(c -> write_subframe!(w, ts[c], n), 1:channels)
    end
    align!(w)
    put!(w, UInt64(crc16(w.buf, 1, w.bytes)), 16)
    return nothing
end
