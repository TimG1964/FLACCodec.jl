# Reading a FLAC stream: metadata, then frames, with checks that hold across frames.

"Something wrong in a file: the `reason`, the byte `offset`, and the zero-based range of `frames` affected, where known."
struct Problem
    reason::String
    offset::Union{Nothing,Int64}
    frames::Union{Nothing,UnitRange{Int64}}
end
function Base.show(io::IO, p::Problem)
    print(io, p.reason)
    p.offset === nothing || print(io, " (at byte ", p.offset, ")")
    p.frames === nothing || print(io, ", frames ", first(p.frames), " to ", last(p.frames))
end

mutable struct FlacDecoder{I<:IO}
    const b::BitReader{I}
    const info::StreamInfo          # the format here is that of the frames
    const metadata::Metadata
    const buffers::FrameBuffers
    const check::Bool
    const problems::Union{Nothing,Vector{Problem}}      # nothing: throw instead
    const firstframe::Int64         # its byte position
    count::Int                      # frames (samples per channel) in the current block
    used::Int                       # how many of those have been delivered
    next::Int64                     # number of the first sample after the current block
    index::Int64                    # number of the next FLAC frame, if numbered so
    firstblock::Int                 # size of the first block
    numbering::Symbol               # :unknown, :frame or :sample: what frame headers count
    short::Bool                     # a block of another size was seen, so a stream numbered by frame must end
    missing::Int64                  # samples lost before the current block, still to be delivered as silence
    ended::Bool
    hashing::Bool                   # every sample so far has gone into the MD5
    const md5::MD5_CTX
    const pcm::Vector{UInt8}
    md5status::Symbol
end

"Throw, or note the problem when recovering."
@noinline function fault!(d::FlacDecoder, reason, offset=nothing, frames=nothing)
    d.problems === nothing && badformat(reason, offset)
    length(d.problems) < 1000 && push!(d.problems, Problem(reason, offset, frames))
    return nothing
end

"Skip any ID3v2 tags, which other programs put first."
function skip_id3!(b::BitReader)
    while nextis(b, "ID3")
        have!(b, 80) || badformat("the file ends too soon", byteoffset(b))
        p = b.pos >> 3
        n = foldl((v, k) -> v << 7 | Int64(b.buf[p+k] & 0x7f), 7:10; init=Int64(0))
        skipbytes!(b, 10 + n + (b.buf[p+6] & 0x10 != 0 ? 10 : 0))
    end
end

function FlacDecoder(b::BitReader; check=true, problems=nothing)
    note(reason, offset) = problems === nothing ? badformat(reason, offset) : (push!(problems, Problem(reason, offset, nothing)); nothing)
    at = byteoffset(b)
    nextis(b, "fLaC") || badformat("not a FLAC stream", at)
    skipbytes!(b, Int64(4))
    info = nothing
    m = Metadata()
    commented = false
    for k in Iterators.countfrom(1)
        at = byteoffset(b)
        head = getbits(b, 32)
        last, type, len = head >> 31 == 1, ((head >> 24) & 0x7f) % Int, (head & 0xffffff) % Int
        type == 127 && badformat("invalid metadata block type", at)
        if type == PADDING
            skipbytes!(b, Int64(len))
        else
            data = getbytes(b, len)
            try
                if type == STREAMINFO
                    k == 1 || note("STREAMINFO is not the first metadata block", at)
                    info === nothing ? (info = parse_streaminfo(data, at + 4)) : note("more than one STREAMINFO block", at)
                elseif type == COMMENTS && commented
                    note("more than one block of tags", at)
                else
                    addblock!(m, type, data, at + 4)
                    commented |= type == COMMENTS
                end
            catch e
                e isa AudioFormatError || rethrow()
                note(e.reason, e.offset)
            end
        end
        last && break
    end
    at = byteoffset(b)
    info === nothing && note("there is no STREAMINFO block", at)
    h = peek_header(b)
    if h isa FrameHeader
        if info === nothing
            h.samplerate > 0 && h.bits > 0 || badformat("there is no STREAMINFO block, and the frames do not give the format", at)
            info = StreamInfo(0, 0, 0, 0, h.samplerate, h.channels, h.bits, 0, NO_MD5)
        end
        differs = mismatch(info, h)
        if differs !== nothing
            note("STREAMINFO and the first frame give different $differs", at)
            info = StreamInfo(info.minblock, info.maxblock, info.minframe, info.maxframe, h.samplerate > 0 ? h.samplerate : info.samplerate,
                h.channels, h.bits > 0 ? h.bits : info.bits, info.frames, info.md5)
        end
    end
    info === nothing && badformat("there is neither a STREAMINFO block nor a valid first frame", at)
    info.bits >= 4 || badformat("a bit depth of $(info.bits) is not allowed", at)
    stored = info.md5 != NO_MD5
    FlacDecoder(b, info, m, FrameBuffers(), check, problems, at, 0, 0, Int64(0), Int64(0), 0, :unknown, false, Int64(0), false,
        check && stored, MD5_CTX(), UInt8[], !stored ? :not_stored : :not_checked)
end

function mismatch(info::StreamInfo, h::FrameHeader)
    h.channels != info.channels && return "numbers of channels"
    h.bits != 0 && h.bits != info.bits && return "bit depths"
    h.samplerate != 0 && h.samplerate != info.samplerate && return "sample rates"
    return nothing
end

"""
Decode the next FLAC frame into `d.buffers`. Returns `false` at the end of the audio, after checking its length and MD5.
"""
function nextblock!(d::FlacDecoder)
    d.ended && return false
    while true
        b = d.b
        total = d.info.frames
        if total > 0 && d.next >= total && !(d.problems !== nothing && d.next > total)
            # Look for more audio, but don't wait for bytes that may never come.
            (b.seekable || bitsleft(b) >= 8MAXHEADER || b.ended) || return finish!(d)
            h = peek_header(b)
            h isa FrameHeader && mismatch(d.info, h) === nothing && follows(d, h) || return finish!(d)
            fault!(d, "there is more audio than the $total frames in STREAMINFO", byteoffset(b))
        end
        at = byteoffset(b)
        from = d.next
        if !have!(b, 8) || trailer(b)
            total > d.next && fault!(d, "the audio ends after $(d.next) of $total frames", at, d.next:total-1)
            return finish!(d)
        end
        try
            h = peek_header(b)
            h isa FrameHeader || badformat(h, at)
            differs = mismatch(d.info, h)
            if differs !== nothing
                fault!(d, "unsupported: different $differs part-way through", at)
                return finish!(d)
            end
            place!(d, h, at)
            decode_frame!(d.buffers, b, h, d.info.bits, d.check)
            accept!(d, h)
            return true
        catch e
            e isa AudioFormatError && d.problems !== nothing || rethrow()
            d.next = from
            h = resync!(d, at)
            lost = h === nothing ? nothing : h.number
            if h === nothing
                fault!(d, e.reason, e.offset, total > from ? (from:total-1) : nothing)
                return finish!(d)
            end
            start = firstsample(d, h)
            start < from && (start = from)
            fault!(d, e.reason, e.offset, start > from ? (from:start-1) : nothing)
            d.missing = start - from
            d.hashing = false
            d.index = h.variable || d.numbering == :sample ? 0 : h.number
            d.next = start
            accept!(d, h)
            return true
        end
    end
end

"Bytes that mark the end of the audio: tags that other programs add."
trailer(b) = nextis(b, "TAG") || nextis(b, "APETAGEX") || nextis(b, "ID3") || nextis(b, "LYRICSBEGIN")

follows(d::FlacDecoder, h) = h.number == (h.variable || d.numbering == :sample ? d.next : d.index)
# A stream with the variable bit, and old ones without it, count samples. The rest count FLAC frames of one size.
firstsample(d::FlacDecoder, h) = h.variable || d.numbering == :sample ? h.number : h.number * blocksize(d, h)
# If the first frame was lost, STREAMINFO has the block size.
blocksize(d::FlacDecoder, h) = d.firstblock > 0 ? d.firstblock : d.info.maxblock > 0 ? d.info.maxblock : h.blocksize

"Check that the frame with header `h` comes next."
function place!(d::FlacDecoder, h::FrameHeader, at)
    if d.next == 0
        h.number == 0 || badformat("the first frame is numbered $(h.number), so earlier audio is missing", at)
    elseif d.numbering == :unknown && !h.variable
        d.numbering = h.number == d.index ? :frame : h.number == d.next ? :sample : :unknown
        d.numbering == :unknown && badformat("frame $(h.number) is out of order", at)
    else
        follows(d, h) || badformat("frame $(h.number) is out of order", at)
    end
    if !h.variable && d.numbering == :frame
        d.short && badformat("the block size changes in a stream that does not allow it", at)
    end
end
function accept!(d::FlacDecoder, h::FrameHeader)
    d.firstblock == 0 && (d.firstblock = d.next == 0 ? h.blocksize : blocksize(d, h))
    h.variable && d.numbering == :unknown && (d.numbering = :sample)
    d.short |= h.blocksize != d.firstblock
    d.count = h.blocksize
    d.used = 0
    d.index += 1
    d.next += h.blocksize
    total = d.info.frames
    if total > 0 && d.next > total && d.next - h.blocksize < total
        fault!(d, "the last frame runs past the $total frames in STREAMINFO", d.b.start)
    end
    d.hashing && hash!(d)
    return nothing
end

function finish!(d::FlacDecoder)
    d.ended = true
    d.count = d.used = 0
    if d.md5status != :not_stored && d.check
        if d.hashing
            good = Tuple(digest!(d.md5)) == d.info.md5
            d.md5status = good ? :match : :mismatch
            good || fault!(d, "the audio does not match its MD5 checksum")
            d.hashing = false
        elseif d.problems !== nothing
            d.md5status = :mismatch
        end
    end
    return false
end

"Find the first frame at or after byte `from` that decodes with a good CRC. Returns its header, with its samples decoded."
function findframe!(d::FlacDecoder, from::Int64, upto::Int64=typemax(Int64))
    b = d.b
    gotobyte!(b, from)
    while have!(b, 8 * 6) && byteoffset(b) < upto
        have!(b, 8MAXHEADER)
        # Scan what is in the buffer, keeping enough for a whole header unless the file ends here.
        p = b.pos >> 3
        stop = b.stop - (b.ended ? 6 : MAXHEADER)
        while p <= stop && !(b.buf[p+1] == 0xff && b.buf[p+2] & 0xfe == 0xf8)
            p += 1
        end
        b.pos = 8p
        if p > stop
            b.ended && return nothing
            refill!(b)
            continue
        end
        at = byteoffset(b)
        at < upto || return nothing
        h = peek_header(b)
        if h isa FrameHeader && mismatch(d.info, h) === nothing
            try
                decode_frame!(d.buffers, b, h, d.info.bits, true)
                return h
            catch e
                e isa AudioFormatError || rethrow()
            end
        end
        gotobyte!(b, at + 1)
    end
    return nothing
end

"After a damaged frame at byte `at`, find the next good one that belongs later in the audio."
function resync!(d::FlacDecoder, at::Int64)
    from = at + 1
    total = d.info.frames
    while true
        h = findframe!(d, from)
        h === nothing && return nothing
        s = firstsample(d, h)
        d.numbering == :unknown && h.variable && (d.numbering = :sample)
        # A frame from before the damage, or far beyond the end, is not the one wanted.
        if s >= d.next && (total == 0 || s < total) && s - d.next <= MAXGAP
            return h
        end
        from = d.b.start + 1
    end
end
const MAXGAP = Int64(1) << 26

"Make sample `n` the next to be delivered."
function seekto!(d::FlacDecoder, n::Int64)
    b = d.b
    b.seekable || throw(ArgumentError("this source cannot seek"))
    d.hashing = false
    d.missing = 0
    start = d.next - d.count
    if d.count > 0 && start <= n < d.next            # already decoded
        d.used = (n - start) % Int
        return
    end
    total = d.info.frames
    if total > 0 && n == total
        d.count = d.used = 0
        d.next = total
        d.ended = true
        return
    end
    learn_numbering!(d)
    # Each pass decodes a frame between two known places, aiming for the one that holds sample n.
    lo, losample = d.firstframe, Int64(0)
    hi = sourcebytes(b)
    hisample = total
    near = 4 * 4096 * d.info.channels
    while hi - lo > near
        aim = lo + (hi - lo) ÷ 2
        if hisample > losample                       # guess from the sample number, but always cut off a fair part
            guess = lo + floor(Int64, (hi - lo) * ((n - losample) / (hisample - losample))) - near ÷ 2
            aim = clamp(guess, lo + (hi - lo) ÷ 16, hi - (hi - lo) ÷ 16)
        end
        h = findframe!(d, aim, hi)
        if h === nothing
            hi = aim
            hisample = total > 0 && hisample == total ? hisample : Int64(0)
            continue
        end
        s = firstsample(d, h)
        if s <= n < s + h.blocksize
            return land!(d, h, s, n)
        elseif s > n
            hi, hisample = aim, s
        else
            lo, losample = b.start, s
        end
    end
    from = lo
    while true
        h = findframe!(d, from)
        h === nothing && break
        s = firstsample(d, h)
        s <= n < s + h.blocksize && return land!(d, h, s, n)
        if s > n
            badformat("frame $n could not be found", b.start)
        end
        from = byteoffset(b)
        if n == s + h.blocksize && !(peek_header(b) isa FrameHeader)     # exactly the end, in a file of unknown length
            d.count = d.used = 0
            d.next = n
            d.ended = true
            return
        end
    end
    total > 0 && badformat("the audio ends before frame $n")
    throw(ArgumentError("cannot seek to $n, which is past the end"))
end
function land!(d::FlacDecoder, h::FrameHeader, s, n)
    d.count = h.blocksize
    d.used = (n - s) % Int
    d.next = s + h.blocksize
    d.index = d.numbering == :frame ? h.number + 1 : Int64(0)
    d.short = h.blocksize != d.firstblock
    d.ended = false
    return nothing
end
"Decode the first two frames, to see what the numbers in their headers count."
function learn_numbering!(d::FlacDecoder)
    d.firstblock > 0 && d.numbering != :unknown && return
    h = findframe!(d, d.firstframe)
    h === nothing && badformat("no valid FLAC frame was found", d.firstframe)
    d.firstblock = h.blocksize
    if h.variable
        d.numbering = :sample
    else
        have!(d.b, 8MAXHEADER)
        k = peek_header(d.b)
        d.numbering = k isa FrameHeader && k.number != 1 && k.number == h.blocksize ? :sample : :frame
    end
    return nothing
end

"Add the current block to the MD5, as little-endian PCM in whole bytes."
function hash!(d::FlacDecoder)
    n = pack!(d.pcm, d.buffers.channels, d.info.channels, 0, d.count, (d.info.bits + 7) ÷ 8)
    update!(d.md5, d.pcm, n)
    return nothing
end
