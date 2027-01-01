# Tags in WAV files: an ID3v2 chunk holds everything, LIST/INFO the basics.

const ID3NAMES = ("TIT2" => "TITLE", "TPE1" => "ARTIST", "TALB" => "ALBUM", "TPE2" => "ALBUMARTIST", "TDRC" => "DATE", "TCON" => "GENRE",
    "TCOM" => "COMPOSER", "TRCK" => "TRACKNUMBER", "TPOS" => "DISCNUMBER", "TIT1" => "GROUPING", "TIT3" => "SUBTITLE", "TPE3" => "CONDUCTOR",
    "TEXT" => "LYRICIST", "TSRC" => "ISRC", "TCOP" => "COPYRIGHT", "TPUB" => "PUBLISHER", "TBPM" => "BPM", "TYER" => "DATE")
const INFONAMES = ("INAM" => "TITLE", "IART" => "ARTIST", "IPRD" => "ALBUM", "ICRD" => "DATE", "IGNR" => "GENRE", "ITRK" => "TRACKNUMBER",
    "ICMT" => "COMMENT", "ICOP" => "COPYRIGHT", "IMUS" => "COMPOSER", "IPRT" => "TRACKNUMBER")
function rename(table, id)
    i = findfirst(p -> p.first == id, table)
    return i === nothing ? nothing : table[i].second
end
function idfor(table, name)
    i = findfirst(p -> samename(p.second, name), table)
    return i === nothing ? nothing : table[i].first
end

latin1(v) = String(map(Char, v))
utf8(v) = (s = String(Vector{UInt8}(v)); isvalid(s) ? s : latin1(v))
function utf16(v, big)
    if length(v) >= 2 && (v[1], v[2]) in ((0xff, 0xfe), (0xfe, 0xff))
        big = v[1] == 0xfe
        v = view(v, 3:length(v))
    end
    units = UInt16[big ? UInt16(v[i]) << 8 | v[i+1] : UInt16(v[i+1]) << 8 | v[i] for i in 1:2:length(v)-1]
    return transcode(String, units)
end
id3text(code, v) = code == 0 ? latin1(v) : code == 1 ? utf16(v, false) : code == 2 ? utf16(v, true) : utf8(v)
"Split at the first terminator: the bytes before it, and those after."
function id3split(code, v)
    step = code in (1, 2) ? 2 : 1
    for i in 1:step:length(v)-step+1
        all(iszero, view(v, i:i+step-1)) && return view(v, 1:i-1), view(v, i+step:length(v))
    end
    return v, view(v, 1:0)
end
syncsafe(v) = foldl((a, x) -> a << 7 | Int(x & 0x7f), v; init=0)
size32(v) = min(be(v), UInt64(1) << 30) % Int           # no tag is this large, and it fits a 32-bit Int
function undo_unsync(v)                 # FF 00 stands for FF
    keep = [!(i > 1 && v[i] == 0x00 && v[i-1] == 0xff) for i in eachindex(v)]
    return v[keep]
end

"Add the tags and pictures of an ID3v2.3 or 2.4 tag to `m`. Damaged or unknown parts are left out."
function read_id3!(m::Metadata, data::Vector{UInt8})
    length(data) >= 10 && data[1:3] == b"ID3" && data[4] in (3, 4) || return m
    v4, flags = data[4] == 4, data[6]
    body = data[11:min(10 + syncsafe(view(data, 7:10)), length(data))]
    flags & 0x80 != 0 && !v4 && (body = undo_unsync(body))
    at = 0
    if flags & 0x40 != 0 && length(body) >= 4
        at = v4 ? syncsafe(view(body, 1:4)) : 4 + size32(view(body, 1:4))
    end
    while 0 <= at && at + 10 < length(body) && body[at+1] != 0x00
        id = latin1(view(body, at+1:at+4))
        size = view(body, at+5:at+8)
        n = v4 ? syncsafe(size) : size32(size)
        kind = body[at+10]
        n <= length(body) - at - 10 || break
        v = body[at+11:at+10+n]
        at += 10 + n
        if v4
            kind & 0x02 != 0 && (v = undo_unsync(v))
            kind & 0x01 != 0 && (v = v[min(5, end + 1):end])           # a length that is not needed
            kind & 0x0c != 0 && continue                               # compressed or encrypted
        else
            kind & 0xc0 != 0 && continue
        end
        length(v) >= 2 && v[1] <= 3 && read_id3_frame!(m, id, Int(v[1]), view(v, 2:length(v)))
    end
    return m
end
function read_id3_frame!(m, id, code, v)
    add(name, text) = foreach(s -> push!(m.tags.pairs, name => String(s)), split(rstrip(text, '\0'), '\0'))
    if id == "TXXX"
        name, rest = id3split(code, v)
        name = replace(id3text(code, name), '=' => '_')
        isempty(name) || add(name, id3text(code, rest))
    elseif id in ("COMM", "USLT")
        length(v) > 3 || return
        _, rest = id3split(code, view(v, 4:length(v)))
        add(id == "COMM" ? "COMMENT" : "LYRICS", id3text(code, rest))
    elseif startswith(id, 'T')
        add(something(rename(ID3NAMES, id), id), id3text(code, v))
    elseif id == "APIC"
        mime, rest = id3split(0, v)
        length(rest) >= 1 || return
        description, picture = id3split(code, view(rest, 2:length(rest)))
        push!(m.pictures, Picture(Vector{UInt8}(picture); type=Int(rest[1]), mime=latin1(mime), description=id3text(code, description)))
    end
    return
end

"An ID3v2.4 tag with all the tags and pictures of `m`; empty if there are none."
function id3_bytes(m::Metadata)
    body = IOBuffer()
    size7(n) = UInt8[(n >> 21) & 0x7f, (n >> 14) & 0x7f, (n >> 7) & 0x7f, n & 0x7f]
    function frame(id, parts...)
        v = reduce(vcat, [Vector{UInt8}(codeunits(p)) for p in parts]; init=UInt8[0x03])
        length(v) < 1 << 28 || throw(ArgumentError("a tag or picture is too large for ID3"))
        write(body, id, size7(length(v)), 0x00, 0x00, v)
    end
    done = String[]
    for (name, _) in m.tags
        any(d -> samename(d, name), done) && continue
        push!(done, name)
        samename(name, MASKTAG) && continue                            # this goes in the header
        text = join(getall(m.tags, name), '\0')
        id = idfor(ID3NAMES, name)
        if id !== nothing
            frame(id, text)
        elseif samename(name, "COMMENT") || samename(name, "LYRICS")
            foreach(t -> frame(samename(name, "COMMENT") ? "COMM" : "USLT", "und\0", t), getall(m.tags, name))
        else
            frame("TXXX", name, "\0", text)
        end
    end
    for p in m.pictures
        frame("APIC", p.mime, "\0", String([p.type % UInt8]), p.description, "\0", String(copy(p.data)))
    end
    v = take!(body)
    isempty(v) && return v
    length(v) < 1 << 28 || throw(ArgumentError("the tags and pictures are too large for ID3"))
    return [b"ID3"; 0x04; 0x00; 0x00; size7(length(v)); v]
end

"Add the tags of a LIST/INFO chunk that `m` does not have already."
function read_info!(m::Metadata, data::Vector{UInt8})
    length(data) >= 4 && data[1:4] == b"INFO" || return m
    new = Pair{String,String}[]
    at = 4
    while at + 8 <= length(data)
        id = latin1(view(data, at+1:at+4))
        n = Int(min(le(view(data, at+5:at+8)), length(data) - at - 8))
        v, _ = id3split(0, view(data, at+9:at+8+n))
        name = something(rename(INFONAMES, id), id)
        '=' in name || haskey(m.tags, name) || push!(new, name => utf8(v))
        at += 8 + n + isodd(n)
    end
    append!(m.tags.pairs, new)
    return m
end
function info_bytes(m::Metadata)
    b = IOBuffer()
    used = String[]
    for (id, name) in INFONAMES
        haskey(m.tags, name) && !(name in used) || continue
        push!(used, name)
        s = m.tags[name] * "\0"
        write(b, id, htol(UInt32(ncodeunits(s))), s)
        isodd(ncodeunits(s)) && write(b, 0x00)
    end
    v = take!(b)
    return isempty(v) ? v : [b"INFO"; v]
end
