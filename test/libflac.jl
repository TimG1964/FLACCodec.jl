# The reference codec, libFLAC, called in this process. Used by the tests and the benchmarks only.
module LibFLAC
using FLAC_jll: libflac, FLAC_jll

mutable struct Sink; out::Vector{UInt8}; pos::Int; end
function _write(::Ptr{Cvoid}, buf::Ptr{UInt8}, n::Csize_t, ::Cuint, ::Cuint, c::Ptr{Cvoid})::Cint
    s = unsafe_pointer_to_objref(c)::Sink
    stop = s.pos + Int(n); stop > length(s.out) && resize!(s.out, stop)
    GC.@preserve s unsafe_copyto!(pointer(s.out, s.pos + 1), buf, n); s.pos = stop
    return 0
end
_wseek(::Ptr{Cvoid}, at::UInt64, c::Ptr{Cvoid})::Cint = ((unsafe_pointer_to_objref(c)::Sink).pos = at; 0)
_wtell(::Ptr{Cvoid}, p::Ptr{UInt64}, c::Ptr{Cvoid})::Cint = (unsafe_store!(p, (unsafe_pointer_to_objref(c)::Sink).pos); 0)

version() = unsafe_string(unsafe_load(cglobal((:FLAC__VERSION_STRING, libflac), Ptr{UInt8})))

"Encode frames × channels Int32 samples. Interleaving is done before the timed call by `interleave`."
encode(x::AbstractMatrix, rate, bits; kw...) = encode_interleaved(interleave(x), size(x, 2), rate, bits; kw...)
interleave(x) = vec(permutedims(Int32.(x)))
function encode_interleaved(x::Vector{Int32}, nch, rate, bits; level=5, blocksize=0, threads=1, md5=true)
    n = length(x) ÷ nch; s = Sink(UInt8[], 0); sizehint!(s.out, length(x) * bits ÷ 8)
    e = @ccall libflac.FLAC__stream_encoder_new()::Ptr{Cvoid}
    try
        set(ok) = Bool(ok) || error("libFLAC refused a setting")
        set(@ccall libflac.FLAC__stream_encoder_set_streamable_subset(e::Ptr{Cvoid}, 0::Cint)::Cint)
        set(@ccall libflac.FLAC__stream_encoder_set_channels(e::Ptr{Cvoid}, nch::Cuint)::Cint)
        set(@ccall libflac.FLAC__stream_encoder_set_bits_per_sample(e::Ptr{Cvoid}, bits::Cuint)::Cint)
        set(@ccall libflac.FLAC__stream_encoder_set_sample_rate(e::Ptr{Cvoid}, rate::Cuint)::Cint)
        set(@ccall libflac.FLAC__stream_encoder_set_compression_level(e::Ptr{Cvoid}, level::Cuint)::Cint)
        set(@ccall libflac.FLAC__stream_encoder_set_do_md5(e::Ptr{Cvoid}, md5::Cint)::Cint)
        blocksize > 0 && set(@ccall libflac.FLAC__stream_encoder_set_blocksize(e::Ptr{Cvoid}, blocksize::Cuint)::Cint)
        threads > 1 && set((@ccall libflac.FLAC__stream_encoder_set_num_threads(e::Ptr{Cvoid}, threads::UInt32)::UInt32) == 0)
        GC.@preserve s x begin
            r = @ccall libflac.FLAC__stream_encoder_init_stream(e::Ptr{Cvoid},
                @cfunction(_write, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Cuint, Cuint, Ptr{Cvoid}))::Ptr{Cvoid},
                @cfunction(_wseek, Cint, (Ptr{Cvoid}, UInt64, Ptr{Cvoid}))::Ptr{Cvoid},
                @cfunction(_wtell, Cint, (Ptr{Cvoid}, Ptr{UInt64}, Ptr{Cvoid}))::Ptr{Cvoid},
                C_NULL::Ptr{Cvoid}, pointer_from_objref(s)::Ptr{Cvoid})::Cint
            r == 0 || error("libFLAC encoder: init status $r")
            n == 0 || Bool(@ccall libflac.FLAC__stream_encoder_process_interleaved(e::Ptr{Cvoid}, x::Ptr{Int32}, n::Cuint)::Cint) || error("libFLAC: encoding failed")
            Bool(@ccall libflac.FLAC__stream_encoder_finish(e::Ptr{Cvoid})::Cint) || error("libFLAC: finishing failed")
        end
    finally
        @ccall libflac.FLAC__stream_encoder_delete(e::Ptr{Cvoid})::Cvoid
    end
    return s.out
end

mutable struct Source
    data::Vector{UInt8}; pos::Int
    out::Matrix{Int32}; frames::Int; rate::Int; bits::Int
    formats::Vector{NTuple{3,Int}}; errors::Int
end
function _read(::Ptr{Cvoid}, buf::Ptr{UInt8}, n::Ptr{Csize_t}, c::Ptr{Cvoid})::Cint
    s = unsafe_pointer_to_objref(c)::Source; k = min(Int(unsafe_load(n)), length(s.data) - s.pos)
    GC.@preserve s unsafe_copyto!(buf, pointer(s.data, s.pos + 1), k); s.pos += k; unsafe_store!(n, k)
    return k == 0 ? 1 : 0
end
function _got(::Ptr{Cvoid}, frame::Ptr{UInt32}, bufs::Ptr{Ptr{Int32}}, c::Ptr{Cvoid})::Cint
    s = unsafe_pointer_to_objref(c)::Source
    n, rate, nch, _, bits = ntuple(i -> Int(unsafe_load(frame, i)), 5)
    f = (rate, nch, bits); (isempty(s.formats) || s.formats[end] != f) && push!(s.formats, f)
    if size(s.out, 2) != nch && s.frames == 0; s.out = Matrix{Int32}(undef, max(n, size(s.out, 1)), nch); end
    size(s.out, 2) == nch || return 0                          # a change of format: only noted in `formats`
    if s.frames + n > size(s.out, 1)
        o = Matrix{Int32}(undef, max(2size(s.out, 1), s.frames + n), nch); o[1:s.frames, :] = view(s.out, 1:s.frames, :); s.out = o
    end
    for j in 1:nch
        p = unsafe_load(bufs, j); GC.@preserve s unsafe_copyto!(pointer(s.out, (j - 1) * size(s.out, 1) + s.frames + 1), p, n)
    end
    s.frames += n; s.rate = rate; s.bits = bits
    return 0
end
_err(::Ptr{Cvoid}, ::Cint, c::Ptr{Cvoid})::Cvoid = ((unsafe_pointer_to_objref(c)::Source).errors += 1; nothing)

"Returns (samples, rate, bits, ok, formats, errors). `ok` is false for a wrong MD5, if `md5`, or a failed decode."
function decode(data::Vector{UInt8}; md5=true, frames=0, channels=1)
    s = Source(data, 0, Matrix{Int32}(undef, frames, channels), 0, 0, 0, NTuple{3,Int}[], 0)
    d = @ccall libflac.FLAC__stream_decoder_new()::Ptr{Cvoid}
    ok = true
    try
        @ccall libflac.FLAC__stream_decoder_set_md5_checking(d::Ptr{Cvoid}, md5::Cint)::Cint
        GC.@preserve s begin
            r = @ccall libflac.FLAC__stream_decoder_init_stream(d::Ptr{Cvoid},
                @cfunction(_read, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Csize_t}, Ptr{Cvoid}))::Ptr{Cvoid},
                C_NULL::Ptr{Cvoid}, C_NULL::Ptr{Cvoid}, C_NULL::Ptr{Cvoid}, C_NULL::Ptr{Cvoid},
                @cfunction(_got, Cint, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Ptr{Int32}}, Ptr{Cvoid}))::Ptr{Cvoid},
                C_NULL::Ptr{Cvoid}, @cfunction(_err, Cvoid, (Ptr{Cvoid}, Cint, Ptr{Cvoid}))::Ptr{Cvoid},
                pointer_from_objref(s)::Ptr{Cvoid})::Cint
            r == 0 || error("libFLAC decoder: init status $r")
            ok &= Bool(@ccall libflac.FLAC__stream_decoder_process_until_end_of_stream(d::Ptr{Cvoid})::Cint)
            ok &= Bool(@ccall libflac.FLAC__stream_decoder_finish(d::Ptr{Cvoid})::Cint)
        end
    finally
        @ccall libflac.FLAC__stream_decoder_delete(d::Ptr{Cvoid})::Cvoid
    end
    x = s.frames == size(s.out, 1) ? s.out : s.out[1:s.frames, :]
    return (samples=x, rate=s.rate, bits=s.bits, ok=ok && s.errors == 0, formats=s.formats, errors=s.errors)
end

_sseek(::Ptr{Cvoid}, at::UInt64, c::Ptr{Cvoid})::Cint = ((unsafe_pointer_to_objref(c)::Source).pos = at; 0)
_stell(::Ptr{Cvoid}, p::Ptr{UInt64}, c::Ptr{Cvoid})::Cint = (unsafe_store!(p, (unsafe_pointer_to_objref(c)::Source).pos); 0)
_slen(::Ptr{Cvoid}, p::Ptr{UInt64}, c::Ptr{Cvoid})::Cint = (unsafe_store!(p, length((unsafe_pointer_to_objref(c)::Source).data)); 0)
_seof(::Ptr{Cvoid}, c::Ptr{Cvoid})::Cint = (s = unsafe_pointer_to_objref(c)::Source; s.pos >= length(s.data))
"Open `data`, then for each position seek there and decode one block. Returns the first sample found at each."
function seeks(data::Vector{UInt8}, positions, channels)
    s = Source(data, 0, Matrix{Int32}(undef, 65536, channels), 0, 0, 0, NTuple{3,Int}[], 0); first = Int32[]
    d = @ccall libflac.FLAC__stream_decoder_new()::Ptr{Cvoid}
    try
        GC.@preserve s begin
            r = @ccall libflac.FLAC__stream_decoder_init_stream(d::Ptr{Cvoid},
                @cfunction(_read, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Csize_t}, Ptr{Cvoid}))::Ptr{Cvoid}, @cfunction(_sseek, Cint, (Ptr{Cvoid}, UInt64, Ptr{Cvoid}))::Ptr{Cvoid},
                @cfunction(_stell, Cint, (Ptr{Cvoid}, Ptr{UInt64}, Ptr{Cvoid}))::Ptr{Cvoid}, @cfunction(_slen, Cint, (Ptr{Cvoid}, Ptr{UInt64}, Ptr{Cvoid}))::Ptr{Cvoid},
                @cfunction(_seof, Cint, (Ptr{Cvoid}, Ptr{Cvoid}))::Ptr{Cvoid}, @cfunction(_got, Cint, (Ptr{Cvoid}, Ptr{UInt32}, Ptr{Ptr{Int32}}, Ptr{Cvoid}))::Ptr{Cvoid},
                C_NULL::Ptr{Cvoid}, @cfunction(_err, Cvoid, (Ptr{Cvoid}, Cint, Ptr{Cvoid}))::Ptr{Cvoid}, pointer_from_objref(s)::Ptr{Cvoid})::Cint
            r == 0 || error("libFLAC decoder: init status $r")
            Bool(@ccall libflac.FLAC__stream_decoder_process_until_end_of_metadata(d::Ptr{Cvoid})::Cint) || error("libFLAC: no metadata")
            for at in positions
                s.frames = 0
                Bool(@ccall libflac.FLAC__stream_decoder_seek_absolute(d::Ptr{Cvoid}, at::UInt64)::Cint) || error("libFLAC: seek failed")
                push!(first, s.out[1, 1])
            end
        end
    finally
        @ccall libflac.FLAC__stream_decoder_delete(d::Ptr{Cvoid})::Cvoid
    end
    return first
end
end
