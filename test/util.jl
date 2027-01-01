# Test signals, and a simple separate FLAC writer that can also make invalid files.
using Test, Random, FLACCodec
using FLACCodec: AudioFormatError
include("libflac.jl")

const FULL = get(ENV, "FLACCODEC_TEST", "quick") == "full"
const SEED = parse(Int, get(ENV, "FLACCODEC_SEED", "20270101"))

top(bits) = Int64(2)^(bits - 1)
toint(x, bits) = Int32.(clamp.(round.(Int64, x .* top(bits)), -top(bits), top(bits) - 1))
"Signals of `n` frames and `ch` channels, by name."
function signals(rng, n, ch, bits)
    t = (1:n) .* (1 .+ 0.01 .* (0:ch-1)')
    hi, lo = Int32(top(bits) - 1), Int32(-top(bits))
    music = 0.25 .* sin.(0.031 .* t) .+ 0.12 .* sin.(0.0873 .* t .+ 1) .+ 0.05 .* sin.(0.41 .* t) .+ 0.003 .* randn(rng, n, ch)
    noise = rand(rng, lo:hi, n, ch)
    waste = bits > 6 ? toint(music, bits - 3) .<< 3 : zeros(Int32, n, ch)
    s = Pair{String,Matrix{Int32}}["silence" => zeros(Int32, n, ch), "constant" => fill(lo + Int32(3), n, ch),
        "square" => Int32[iseven(i ÷ 50) ? hi : lo for i in 1:n, _ in 1:ch], "alternating" => Int32[isodd(i + c) ? hi : lo for i in 1:n, c in 1:ch],
        "impulses" => Int32[i % 997 == 5 ? hi : 0 for i in 1:n, _ in 1:ch], "noise" => noise, "sine" => toint(0.9 .* sin.(0.05 .* t), bits),
        "music" => toint(music, bits), "wasted bits" => waste]
    if ch == 2
        m = toint(music, bits)[:, 1]
        push!(s, "same" => [m m], "inverted" => [m max.(-Int64.(m), lo) .% Int32], "far apart" => [fill(hi, n) fill(lo, n)])
    end
    return s
end

# ---- a FLAC writer made of bits, for crafting frames ----
struct Bits; v::Vector{Bool}; end
Bits() = Bits(Bool[])
put!(b::Bits, x, n) = (for k in n-1:-1:0; push!(b.v, (Int128(x) >> k) & 1 == 1); end; b)
align!(b::Bits) = (while length(b.v) % 8 != 0; push!(b.v, false); end; b)
bytes(b::Bits) = [foldl((a, x) -> a << 1 | UInt8(x), b.v[i:i+7]; init=0x00) for i in 1:8:length(b.v)]
function crc(data, poly, n)
    c = 0
    for byte in data, k in 7:-1:0
        bit = (c >> (n - 1)) & 1 ⊻ (byte >> k) & 1
        c = (c << 1) & (1 << n - 1)
        bit == 1 && (c ⊻= poly)
    end
    return c
end
function number!(b, x)
    x < 0x80 && return put!(b, x, 8)
    n = 2
    while x >= Int64(1) << (5n + 1); n += 1; end
    put!(b, (0xff << (8 - n)) & 0xff | x >> 6(n - 1), 8)
    for k in n-2:-1:0; put!(b, 0x80 | (x >> 6k) & 0x3f, 8); end
end
"""
One frame. `sub(b, c)` writes subframe `c`; keywords set header fields, including to invalid values.
"""
function frame(sub, number, blocksize; channels=1, bits=16, variable=false, ccode=channels - 1, dcode=Dict(8 => 1, 12 => 2, 16 => 4, 20 => 5, 24 => 6, 32 => 7)[bits],
    rcode=9, bcode=7, reserved1=0, reserved2=0, sync=0x3ffe, badcrc8=0, badcrc16=0, padding=0)
    b = Bits()
    put!(b, sync, 14); put!(b, reserved1, 1); put!(b, variable, 1); put!(b, bcode, 4); put!(b, rcode, 4); put!(b, ccode, 4); put!(b, dcode, 3); put!(b, reserved2, 1)
    number!(b, number)
    bcode == 6 && put!(b, blocksize - 1, 8); bcode == 7 && put!(b, blocksize - 1, 16)
    put!(b, crc(bytes(b), 0x07, 8) ⊻ badcrc8, 8)
    for c in 1:channels; sub(b, c); end
    while length(b.v) % 8 != 0; push!(b.v, padding == 1); end
    put!(b, crc(bytes(b), 0x8005, 16) ⊻ badcrc16, 16)
    return bytes(b)
end
verbatim(x, bits) = (b, c) -> (put!(b, 1 << 1, 8); foreach(v -> put!(b, v, bits), view(x, :, c)))
function streaminfo(; minblock=16, maxblock=65535, rate=44100, channels=1, bits=16, frames=0, md5=zeros(UInt8, 16))
    b = Bits()
    put!(b, minblock, 16); put!(b, maxblock, 16); put!(b, 0, 48); put!(b, rate, 20); put!(b, channels - 1, 3); put!(b, bits - 1, 5); put!(b, frames, 36)
    return [bytes(b); md5]
end
block(type, data; last=false, len=length(data)) = [UInt8(type | (last ? 0x80 : 0)); reverse(reinterpret(UInt8, [UInt32(len)]))[2:4]; data]
flac(frames...; kw...) = reduce(vcat, [b"fLaC"; block(0, streaminfo(; kw...); last=true); frames...])

"What an operation on damaged input gave: its value, or the reason in an AudioFormatError. Anything else propagates."
function outcome(f)
    try
        return f()
    catch e
        e isa AudioFormatError || rethrow()
        return e.reason
    end
end
readbytes(x; kw...) = read_audio(IOBuffer(Vector{UInt8}(x)); kw...)
quietly(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
ours(x, rate, bits; kw...) = (io = IOBuffer(); write_audio(io, x, rate; bits, format=:flac, kw...); take!(io))

# ---- streams with limits ----
"A stream that cannot seek and gives its bytes in small pieces, like a pipe."
mutable struct Drip <: IO; data::Vector{UInt8}; at::Int; end
Base.eof(s::Drip) = s.at >= length(s.data)
Base.bytesavailable(s::Drip) = min(777, length(s.data) - s.at)
Base.read(s::Drip, ::Type{UInt8}) = (s.at += 1; s.data[s.at])
Base.isopen(::Drip) = true
Base.seek(::Drip, _) = error("cannot seek"); Base.position(::Drip) = error("no position")
"The writing end of a pipe."
struct Pipeish <: IO; out::IOBuffer; end
Base.unsafe_write(p::Pipeish, q::Ptr{UInt8}, n::UInt) = unsafe_write(p.out, q, n)
Base.write(p::Pipeish, b::UInt8) = write(p.out, b)
"A huge file: some bytes, then zeros."
mutable struct Virtual <: IO; head::Vector{UInt8}; size::Int64; at::Int64; end
Base.eof(s::Virtual) = s.at >= s.size
Base.bytesavailable(s::Virtual) = Int(min(s.size - s.at, 1 << 20))
Base.read(s::Virtual, ::Type{UInt8}) = (s.at += 1; s.at <= length(s.head) ? s.head[s.at] : 0x00)
Base.position(s::Virtual) = s.at; Base.seek(s::Virtual, n::Integer) = (s.at = n; s); Base.seekend(s::Virtual) = (s.at = s.size; s)

function walk(rng, r, x, steps)
    n = size(x, 1); ok = true; at = 0
    for _ in 1:steps
        if rand(rng) < 0.5
            at = rand(rng) < 0.1 ? rand(rng, (0, n)) : rand(rng, 0:n); seek(r, at)
        end
        k = rand(rng, (0, 1, 7, 500, 4096, 10_000))
        ok &= position(r) == at && read(r, k) == x[at+1:min(at + k, n), :]
        at = min(at + k, n)
        ok &= eof(r) == (at == n)
    end
    return ok
end

# ---- WAV files in pieces ----
le(x...) = reduce(vcat, [collect(reinterpret(UInt8, [htol(v)])) for v in x]; init=UInt8[])
chunk(id, data; len=length(data), pad=isodd(length(data))) = [Vector{UInt8}(id); le(UInt32(len)); data; zeros(UInt8, pad)]
riff(chunks...; id="RIFF", size=4 + sum(length, chunks)) = [Vector{UInt8}(id); le(UInt32(size)); b"WAVE"; chunks...]
fmt(code, ch, bits; rate=44100, width=cld(bits, 8), ext=nothing, mask=0x3) = chunk("fmt ", [le(UInt16(ext === nothing ? code : 0xfffe), UInt16(ch), UInt32(rate),
    (rate * ch * width) % UInt32, UInt16(ch * width), UInt16(ext === nothing ? bits : 8width)); ext === nothing ? UInt8[] : [le(UInt16(22), UInt16(ext), UInt32(mask), UInt16(code)); FLACCodec.SUBTYPE]])
