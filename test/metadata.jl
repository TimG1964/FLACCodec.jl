# Tags, pictures, cue sheets and unknown blocks, checked with metaflac.
using FLAC_jll: metaflac
const T = FLACCodec.Tags
@testset "metadata" begin
    P = FLACCodec; rng = Xoshiro(SEED + 6); x = Dict(signals(rng, 3000, 2, 16))["music"]
    trip(m; format=:flac) = (io = IOBuffer(); write_audio(io, x, 44100; bits=16, metadata=m, format); a = read_audio(seekstart(io)); @assert a.samples == x; a.metadata)
    @testset "Tags" begin
        t = T("Title" => "a", "ARTIST" => "b", "artist" => "c")
        @test t["TITLE"] == "a" && t["Artist"] == "b" && P.getall(t, "artist") == ["b", "c"] && length(t) == 3
        @test haskey(t, "title") && !haskey(t, "x") && get(t, "x", 1) == 1 && collect(t)[3] == ("artist" => "c")
        @test_throws KeyError t["x"]
        t["ARTIST"] = ["d", "e"]; @test collect(t) == ["Title" => "a", "ARTIST" => "d", "ARTIST" => "e"]
        t["new"] = "n"; push!(t, "new" => "m"); @test P.getall(t, "NEW") == ["n", "m"]; delete!(t, "New"); @test length(t) == 3
        for bad in ("", "a=b", "é", "a\n"); @test_throws ArgumentError push!(t, bad => "x"); @test_throws ArgumentError t[bad] = "x"; end
        @test copy(t) == t && hash(copy(t)) == hash(t) && occursin("ARTIST", sprint(show, MIME"text/plain"(), t))
    end
    pics = [P.Picture(rand(rng, UInt8, 200_001); type=3, mime="image/png", description="Clúdach 表紙", width=10, height=20, depth=24), P.Picture(UInt8[]; type=0, mime="-->")]
    tags = T("TITLE" => "Tús agus críoch", "ARTIST" => "甲", "artist" => "乙", "EMPTY" => "", "Equals" => "a=b=c", "COMMENT" => "line 1\nline 2")
    @testset "FLAC round trip" begin
        sheet = P.CueSheet("1234567890123", 88200, true, [P.CueTrack(0, 1, "ABCDE1234567", true, false, [P.CueIndex(0, 1), P.CueIndex(588, 2)]), P.CueTrack(3000, 170, "", true, false, P.CueIndex[])])
        m = P.Metadata(; tags, pictures=pics, cuesheet=sheet); append!(m.other, [P.RawBlock(2, [b"abcd"; rand(rng, UInt8, 50)]), P.RawBlock(99, rand(rng, UInt8, 1000)), P.RawBlock(7, UInt8[])])
        b = trip(m); @test b.tags == tags && b.pictures == pics && b.cuesheet == sheet && b.other == m.other && startswith(b.vendor, "FLACCodec")
        c = trip(b); @test c == b
        mktempdir() do dir
            p = joinpath(dir, "a.flac"); write_audio(p, x, 44100; bits=16, metadata=m)
            run1(args...) = read(`$(metaflac()) --no-utf8-convert $args $p`, String)
            @test replace(run1("--export-tags-to=-"), "\r" => "") == join(["$k=$v\n" for (k, v) in tags])
            @test occursin("1234567890123", run1("--export-cuesheet-to=-"))
            out = joinpath(dir, "pic"); run1("--block-number=3", "--export-picture-to=$out"); @test read(out) == pics[1].data
            listing = run1("--list"); @test occursin("type: 99", listing) && occursin("ABCDE1234567", listing)
            # Changes made by metaflac are read back.
            run1("--set-tag=MOOD=ciúin"); @test read_audio(p).metadata.tags["mood"] == "ciúin"
            run1("--remove-all"); q = read_audio(p); @test isempty(q.metadata.tags) && isempty(q.metadata.pictures) && q.samples == x
        end
        bad = P.Metadata(); push!(bad.pictures, P.Picture(zeros(UInt8, 1 << 24))); @test_throws ArgumentError trip(bad)
    end
    @testset "odd tags from other programs" begin
        comments(entries...) = reduce(vcat, [le(UInt32(3)); b"abc"; le(UInt32(length(entries))); [[le(UInt32(length(e))); e] for e in entries]...])
        withblocks(bl...) = [b"fLaC"; block(0, streaminfo(; frames=32)); bl...; frame(verbatim(zeros(Int, 32, 1), 16), 0, 32)]
        raw = Vector{UInt8}(withblocks(block(4, comments(b"no equals", b"A=\xff\xfe", b"=x"); last=true)))
        t = readbytes(raw).metadata.tags; @test collect(t)[1] == ("no equals" => "") && codeunits(t["a"]) == b"\xff\xfe"
        @test occursin("more than one", outcome(() -> readbytes(withblocks(block(4, comments()), block(4, comments(); last=true)))))
        for bad in ([le(UInt32(Int64(2)^31)); 1], [comments(); UInt8[]][1:5], le(UInt32(0), UInt32(1000)))
            v = withblocks(block(4, bad; last=true)); @test occursin("runs past the end", outcome(() -> readbytes(v)))
            @test quietly(() -> readbytes(v; damaged=:recover)).samples == zeros(32, 1)
        end
        big = [fill(0xff, 4); zeros(UInt8, 8); fill(0xff, 16); zeros(UInt8, 4)]           # the largest numbers a picture can hold
        p = readbytes(withblocks(block(6, big; last=true))).metadata.pictures[1]; @test p.type == p.width == p.colours == Int64(2)^32 - 1
        for type in (3, 5, 6), data in (UInt8[1, 2, 3], fill(0xff, 40)); @test outcome(() -> readbytes(withblocks(block(type, data; last=true)))) isa String; end
    end
    @testset "WAV round trip" begin
        b = trip(P.Metadata(; tags, pictures=pics); format=:wav)
        @test P.getall(b.tags, "artist") == ["甲", "乙"] && all(haskey(b.tags, k) && P.getall(b.tags, k) == P.getall(tags, k) for (k, _) in tags if k != "EMPTY")
        @test [(p.type, p.mime, p.description, p.data) for p in b.pictures] == [(p.type, p.mime, p.description, p.data) for p in pics]
        for (mask, kept) in ("0x3F" => "0x3F", "0x60F" => nothing)
            io = IOBuffer(); write_audio(io, zeros(Int, 5, 6), 44100; bits=16, format=:wav, metadata=P.Metadata(tags=T(P.MASKTAG => mask)))
            @test get(read_audio(seekstart(io)).metadata.tags, P.MASKTAG, nothing) == kept
        end
        m = P.Metadata(); push!(m.other, P.RawBlock(2, UInt8[1, 2, 3, 4])); @test_logs (:warn, r"cannot store") trip(m; format=:wav)
        @test_logs trip(P.Metadata(; tags); format=:wav)
    end
    @testset "ID3 and INFO from other programs" begin
        size4(n) = UInt8[(n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff]; size7(n) = UInt8[(n >> 21) & 0x7f, (n >> 14) & 0x7f, (n >> 7) & 0x7f, n & 0x7f]
        fr(id, data; v=3, flag=0x00) = [Vector{UInt8}(id); (v == 4 ? size7 : size4)(length(data)); 0x00; flag; data]
        id3(frames...; v=3, flags=0x00) = (b = reduce(vcat, frames; init=UInt8[]); [b"ID3"; UInt8(v); 0x00; flags; size7(length(b)); b])
        u16(s) = [0xff; 0xfe; collect(reinterpret(UInt8, htol.(transcode(UInt16, s))))]
        got(bytes, info=UInt8[]) = readbytes(riff(chunk("LIST", info), fmt(1, 1, 16), chunk("data", le(Int16(1))), chunk("id3 ", Vector{UInt8}(bytes)))).metadata
        t = got(id3(fr("TIT2", [0x01; u16("Tús")]), fr("TPE1", [0x00; 0xc9; b"ire"]), fr("TYER", [0x00; b"1976"]), fr("TXXX", [0x01; u16("Mood"); 0x00; 0x00; u16("calm")]), fr("TKEY", [0x00; b"Am"]),
            fr("COMM", [0x00; b"eng"; b"d"; 0x00; b"hello"]), fr("PRIV", UInt8[1, 2, 3]))).tags
        @test collect(t) == ["TITLE" => "Tús", "ARTIST" => "Éire", "DATE" => "1976", "Mood" => "calm", "TKEY" => "Am", "COMMENT" => "hello"]
        @test got(id3(fr("TPE1", [0x03; b"a\0b\0"]; v=4), fr("TALB", [0x02; 0x00; 0x41]; v=4); v=4)).tags == T("ARTIST" => "a", "ARTIST" => "b", "ALBUM" => "A")
        @test (f = fr("APIC", [0x00; b"image/jpeg"; 0x00; 0x03; 0x00; 0xff; 0xd8]); got(id3([f[1:end-1]; 0x00; f[end]]; flags=0x80))).pictures[1].data == [0xff, 0xd8]
        info(pairs...) = reduce(vcat, [Vector{UInt8}(b"INFO"); [chunk(k, Vector{UInt8}(v)) for (k, v) in pairs]...])
        t = got(id3(fr("TIT2", [0x00; b"from ID3"])), info("INAM" => b"from INFO\0", "IART" => b"\xc9ire\0", "ISFT" => b"prog")).tags
        @test t["TITLE"] == "from ID3" && t["ARTIST"] == "Éire" && t["ISFT"] == "prog"
        good = id3(fr("TIT2", [0x01; u16("x")]), fr("APIC", [0x00; b"image/jpeg"; 0x00; 0x03; 0x00; 0xff; 0xd8]), fr("COMM", [0x01; b"eng"; u16("d"); 0; 0; u16("t")]))
        for i in eachindex(good), v in (0x00, 0x01, 0x7f, 0xff); q = copy(good); q[i] = v; @test got(q) isa P.Metadata; end
        for n in 0:length(good); @test got(good[1:n]) isa P.Metadata; end
    end
end
