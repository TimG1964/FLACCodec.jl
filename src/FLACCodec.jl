"""
Read and write FLAC (RFC 9639) and WAV in pure Julia, bit for bit.
"""
module FLACCodec

using MD5: MD5_CTX
using SHA: update!, digest!
using PrecompileTools: @compile_workload, @setup_workload

export read_audio, write_audio, audio_info, verify, open_audio, create_audio, Audio, AudioFormatError

include("errors.jl")
include("crc.jl")
include("bitreader.jl")
include("bitwriter.jl")
include("frame.jl")
include("metadata.jl")
include("pcm.jl")
include("flacreader.jl")
include("encode.jl")
include("flacwriter.jl")
include("id3.jl")
include("wav.jl")
include("reader.jl")
include("writer.jl")
include("precompile.jl")

end
