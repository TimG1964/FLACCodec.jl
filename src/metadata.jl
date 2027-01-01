"""
    FLACCodec.Tags

Ordered `name => value` pairs. Repeats and the original spelling are kept; names match in any letter case.

- `tags[name]`: the first value, or a `KeyError`. `get(tags, name, default)` and `haskey(tags, name)` also work.
- `FLACCodec.getall(tags, name)`: every value, as a vector.
- `tags[name] = value` or `= [values...]`: replace all values of `name`.
- `push!(tags, name => value)`: add one, keeping others. `delete!(tags, name)`: remove all of them.
- Iterating gives every pair in order.

A tag in a file with no `=` is read as a name with an empty value. Bytes that are not valid UTF-8 are kept unchanged.
"""
struct Tags
    pairs::Vector{Pair{String,String}}
end
Tags() = Tags(Pair{String,String}[])
Tags(pairs::Pair...) = (t = Tags(); foreach(p -> push!(t, p), pairs); t)

lowerbyte(c::UInt8) = 0x41 <= c <= 0x5a ? c | 0x20 : c
samename(a, b) = ncodeunits(a) == ncodeunits(b) && all(lowerbyte(x) == lowerbyte(y) for (x, y) in zip(codeunits(a), codeunits(b)))
function checkname(name)
    !isempty(name) && all(c -> ' ' <= c <= '}' && c != '=', name) || throw(ArgumentError("invalid tag name $(repr(name))"))
    return String(name)
end

Base.length(t::Tags) = length(t.pairs)
Base.isempty(t::Tags) = isempty(t.pairs)
Base.eltype(::Type{Tags}) = Pair{String,String}
Base.iterate(t::Tags, s...) = iterate(t.pairs, s...)
Base.:(==)(a::Tags, b::Tags) = a.pairs == b.pairs
Base.hash(t::Tags, h::UInt) = hash(t.pairs, hash(:Tags, h))
Base.copy(t::Tags) = Tags(copy(t.pairs))
Base.haskey(t::Tags, name::AbstractString) = any(p -> samename(p.first, name), t.pairs)
function Base.get(t::Tags, name::AbstractString, default)
    i = findfirst(p -> samename(p.first, name), t.pairs)
    return i === nothing ? default : t.pairs[i].second
end
function Base.getindex(t::Tags, name::AbstractString)
    v = get(t, name, nothing)
    return v === nothing ? throw(KeyError(name)) : v
end
"""
    FLACCodec.getall(tags, name) -> Vector{String}

Every value of the tag `name`, in order.
"""
getall(t::Tags, name::AbstractString) = [p.second for p in t.pairs if samename(p.first, name)]
Base.push!(t::Tags, p::Pair) = (push!(t.pairs, checkname(p.first) => String(p.second)); t)
Base.delete!(t::Tags, name::AbstractString) = (filter!(p -> !samename(p.first, name), t.pairs); t)
Base.setindex!(t::Tags, value::AbstractString, name::AbstractString) = setindex!(t, [value], name)
function Base.setindex!(t::Tags, values::AbstractVector{<:AbstractString}, name::AbstractString)
    checkname(name)
    at = something(findfirst(p -> samename(p.first, name), t.pairs), length(t.pairs) + 1)
    delete!(t, name)
    splice!(t.pairs, at:at-1, [String(name) => String(v) for v in values])
    return t
end
function Base.show(io::IO, ::MIME"text/plain", t::Tags)
    print(io, "Tags with ", length(t), length(t) == 1 ? " entry" : " entries")
    foreach(p -> print(io, "\n  ", p.first, " = ", repr(p.second)), t)
end

"""
    FLACCodec.Picture(data; type = 3, mime = "image/jpeg", description = "", width = 0, height = 0, depth = 0, colours = 0)

An embedded picture. `type` 3 is the front cover; RFC 9639 lists the others. Sizes of 0 mean "not stated".
"""
struct Picture
    type::Int64
    mime::String
    description::String
    width::Int64
    height::Int64
    depth::Int64
    colours::Int64
    data::Vector{UInt8}
end
Picture(data; type=3, mime="image/jpeg", description="", width=0, height=0, depth=0, colours=0) =
    Picture(type, mime, description, width, height, depth, colours, data)

"A seek point: first `sample` of a FLAC frame, its byte `offset` from the first FLAC frame, and its number of `frames`."
struct SeekPoint
    sample::Int64
    offset::Int64
    frames::Int
end

"A point in a `CueTrack`: its `offset` in samples and its `number`."
struct CueIndex
    offset::Int64
    number::Int
end
"A track of a `CueSheet`. `offset` and the offsets of `indices` are in samples; the latter count from the track's start."
struct CueTrack
    offset::Int64
    number::Int
    isrc::String
    audio::Bool
    preemphasis::Bool
    indices::Vector{CueIndex}
end
"The layout of a disc: its `catalogue` number, samples of `leadin`, whether it is a `cd`, and its `tracks`, the last being the lead-out."
struct CueSheet
    catalogue::String
    leadin::Int64
    cd::Bool
    tracks::Vector{CueTrack}
end

"A FLAC metadata block kept as bytes."
struct RawBlock
    type::Int
    data::Vector{UInt8}
end

"""
    FLACCodec.Metadata()

- `tags::Tags`
- `pictures::Vector{Picture}`: each has `type`, `mime`, `description`, `width`, `height`, `depth`, `colours` and `data`.
- `cuesheet::Union{Nothing, CueSheet}`
- `seektable::Vector{SeekPoint}`: as read. Ignored when writing; a new table is made.
- `vendor::String`: the program that wrote the file, as read. New files name FLACCodec and its version.
- `other::Vector{RawBlock}`: APPLICATION and unknown FLAC blocks, kept byte for byte. They cannot be stored in WAV, so
  writing them there warns.

For WAV, tags and pictures are read from ID3 and `LIST/INFO`, with ID3 preferred, and written to both where they fit. A
speaker layout in a WAV header becomes the tag `WAVEFORMATEXTENSIBLE_CHANNEL_MASK`, as RFC 9639 describes, and back.
ID3 tags around FLAC data are skipped. FLAC's own tags are used.
"""
mutable struct Metadata
    tags::Tags
    pictures::Vector{Picture}
    cuesheet::Union{Nothing,CueSheet}
    seektable::Vector{SeekPoint}
    vendor::String
    other::Vector{RawBlock}
end
Metadata(; tags=Tags(), pictures=Picture[], cuesheet=nothing) = Metadata(tags, pictures, cuesheet, SeekPoint[], "", RawBlock[])
for T in (:Picture, :CueTrack, :CueSheet, :RawBlock, :Metadata)
    @eval Base.:(==)(a::$T, b::$T) = all(f -> getfield(a, f) == getfield(b, f), fieldnames($T))
    @eval Base.hash(a::$T, h::UInt) = foldl((h, f) -> hash(getfield(a, f), h), fieldnames($T); init=hash($(QuoteNode(T)), h))
end
Base.show(io::IO, p::Picture) = print(io, "Picture(", p.type, ", ", repr(p.mime), ", ", length(p.data), " bytes)")
Base.show(io::IO, b::RawBlock) = print(io, "RawBlock(", b.type, ", ", length(b.data), " bytes)")
function Base.show(io::IO, m::Metadata)
    print(io, "Metadata(", length(m.tags), " tags, ", length(m.pictures), " pictures")
    m.cuesheet === nothing || print(io, ", cue sheet")
    isempty(m.other) || print(io, ", ", length(m.other), " other blocks")
    print(io, ")")
end

const VENDOR = "FLACCodec.jl " * string(pkgversion(@__MODULE__))
const STREAMINFO, PADDING, APPLICATION, SEEKTABLE, COMMENTS, CUESHEET, PICTURE = 0:6

struct StreamInfo
    minblock::Int
    maxblock::Int
    minframe::Int
    maxframe::Int
    samplerate::Int
    channels::Int
    bits::Int
    frames::Int64                   # 0: unknown
    md5::NTuple{16,UInt8}           # all zero: not stored
end
const NO_MD5 = ntuple(_ -> 0x00, 16)

# Takes fields from a block in memory, with every length checked against it.
mutable struct Cursor
    const data::Vector{UInt8}
    at::Int
    const offset::Int64             # of the block in the source, for messages
end
function field!(c::Cursor, n::Integer)
    0 <= n <= length(c.data) - c.at || badformat("a metadata field runs past the end of its block", c.offset + c.at)
    c.at += n
    return view(c.data, c.at-n+1:c.at)
end
be(v) = foldl((a, x) -> a << 8 | UInt64(x), v; init=UInt64(0))
le(v) = foldr((x, a) -> a << 8 | UInt64(x), v; init=UInt64(0))
takebe!(c::Cursor, n) = Int64(be(field!(c, n)))
takele!(c::Cursor, n) = Int64(le(field!(c, n)))
function takecount!(c::Cursor)                 # an unsigned 64-bit sample count
    v = be(field!(c, 8))
    v <= typemax(Int64) || badformat("a sample number in the metadata is too large", c.offset + c.at - 8)
    return v % Int64
end
taketext!(c::Cursor, n) = String(Vector{UInt8}(field!(c, n)))
padded(c::Cursor, n) = String(Vector{UInt8}(rstrip_nul(field!(c, n))))
rstrip_nul(v) = view(v, 1:something(findlast(!=(0x00), v), 0))

function parse_streaminfo(data, offset)
    length(data) == 34 || badformat("STREAMINFO has the wrong length", offset)
    c = Cursor(data, 0, offset)
    a, b, lo, hi = takebe!(c, 2), takebe!(c, 2), takebe!(c, 3), takebe!(c, 3)
    v = be(field!(c, 8))
    return StreamInfo(a, b, lo, hi, (v >> 44) % Int, ((v >> 41) & 7) % Int + 1, ((v >> 36) & 31) % Int + 1,
        (v & 0xfffffffff) % Int64, NTuple{16,UInt8}(field!(c, 16)))
end

"Add a metadata block to `m`. Throws if it is damaged, leaving `m` as it was."
function addblock!(m::Metadata, type::Int, data::Vector{UInt8}, offset)
    c = Cursor(data, 0, offset)
    if type == PADDING
    elseif type == SEEKTABLE
        length(data) % 18 == 0 || badformat("the seek table has the wrong length", offset)
        points = SeekPoint[]
        for _ in 1:length(data)÷18
            s, o, n = be(field!(c, 8)), be(field!(c, 8)), takebe!(c, 2)
            s == typemax(UInt64) && continue                        # a placeholder
            max(s, o) <= typemax(Int64) || badformat("a seek point is too large", offset + c.at)
            push!(points, SeekPoint(s, o, n))
        end
        m.seektable = points
    elseif type == COMMENTS
        vendor = taketext!(c, takele!(c, 4))
        pairs = Pair{String,String}[]
        for _ in 1:takele!(c, 4)
            s = field!(c, takele!(c, 4))
            k = something(findfirst(==(UInt8('=')), s), length(s) + 1)
            push!(pairs, String(s[1:k-1]) => String(s[k+1:end]))
        end
        m.vendor = vendor
        append!(m.tags.pairs, pairs)
    elseif type == CUESHEET
        catalogue, leadin, cd = padded(c, 128), takecount!(c), takebe!(c, 1) & 0x80 != 0
        field!(c, 258)
        tracks = CueTrack[]
        for _ in 1:takebe!(c, 1)
            at, number, isrc, flags = takecount!(c), takebe!(c, 1), padded(c, 12), takebe!(c, 1)
            field!(c, 13)
            indices = [(o = takecount!(c); i = CueIndex(o, takebe!(c, 1)); field!(c, 3); i) for _ in 1:takebe!(c, 1)]
            push!(tracks, CueTrack(at, number, isrc, flags & 0x80 == 0, flags & 0x40 != 0, indices))
        end
        m.cuesheet = CueSheet(catalogue, leadin, cd, tracks)
    elseif type == PICTURE
        kind = takebe!(c, 4)
        mime = taketext!(c, takebe!(c, 4))
        description = taketext!(c, takebe!(c, 4))
        w, h, d, n = ntuple(_ -> takebe!(c, 4), 4)
        push!(m.pictures, Picture(kind, mime, description, w, h, d, n, Vector{UInt8}(field!(c, takebe!(c, 4)))))
    else
        push!(m.other, RawBlock(type, data))
    end
    return m
end

"The blocks to write for `m`, other than STREAMINFO and the seek table."
function blocks_of(m::Metadata)
    out = Tuple{Int,Vector{UInt8}}[(COMMENTS, comment_block(m.tags))]
    for p in m.pictures
        b = IOBuffer()
        u4(x) = write(b, hton(UInt32(x)))
        u4(p.type)
        foreach(s -> (u4(ncodeunits(s)); write(b, s)), (p.mime, p.description))
        foreach(u4, (p.width, p.height, p.depth, p.colours, length(p.data)))
        write(b, p.data)
        push!(out, (PICTURE, take!(b)))
    end
    sheet = m.cuesheet
    sheet === nothing || push!(out, (CUESHEET, cuesheet_block(sheet)))
    append!(out, [(b.type, b.data) for b in m.other])
    return out
end
function comment_block(tags::Tags)
    b = IOBuffer()
    text(s::String) = write(b, htol(UInt32(ncodeunits(s))), s)
    text(VENDOR)
    write(b, htol(UInt32(length(tags))))
    foreach(p -> text(p.first * "=" * p.second), tags)
    return take!(b)
end
function cuesheet_block(s::CueSheet)
    b = IOBuffer()
    fixed(t, n) = ncodeunits(t) <= n ? (write(b, t); write(b, zeros(UInt8, n - ncodeunits(t)))) : throw(ArgumentError("$(repr(t)) is too long for a cue sheet"))
    fixed(s.catalogue, 128)
    write(b, hton(s.leadin), s.cd ? 0x80 : 0x00, zeros(UInt8, 258), UInt8(length(s.tracks)))
    for t in s.tracks
        write(b, hton(t.offset), UInt8(t.number))
        fixed(t.isrc, 12)
        write(b, (t.audio ? 0x00 : 0x80) | (t.preemphasis ? 0x40 : 0x00), zeros(UInt8, 13), UInt8(length(t.indices)))
        foreach(i -> write(b, hton(i.offset), UInt8(i.number), zeros(UInt8, 3)), t.indices)
    end
    return take!(b)
end
