# Compile the common paths when the package is installed, so that first use is quick.
@setup_workload begin
    x = Int32[round(Int32, 9000 * sin(0.03 * i * c)) + (i * i * 7919) % 17 for i in 1:9000, c in 1:2]
    @compile_workload begin
        mktempdir() do dir
            m = Metadata(; tags=Tags("TITLE" => "x", "ARTIST" => "y"))
            for (name, bits) in (("a.flac", 16), ("b.flac", 24), ("c.wav", 16), ("d.wav", 24))
                path = joinpath(dir, name)
                for threads in (1, 2)
                    write_audio(path, x, 44100; bits, metadata=m, threads, overwrite=true)
                end
                a = read_audio(path)
                read_audio(IOBuffer(read(path)))
                write_audio(path, a; overwrite=true)
                audio_info(path)
                verify(path)
                open_audio(path) do r
                    seek(r, 5000)
                    read(r, 100)
                end
            end
            io = IOBuffer()
            write_audio(io, x, 44100; bits=16, format=:flac, level=8, threads=1)
            write_audio(io, x, 44100; bits=16, format=:flac, level=0, threads=1)
        end
    end
end
