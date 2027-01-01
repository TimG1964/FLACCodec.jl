# To be written in the metadata and WAV stage.
mutable struct WavDecoder end
WavDecoder(b::BitReader; kw...) = badformat("WAV is not supported yet")
struct WavEncoder end
WavEncoder(io::IO; kw...) = throw(ArgumentError("WAV is not supported yet"))
