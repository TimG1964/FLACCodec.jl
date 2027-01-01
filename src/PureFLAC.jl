module PureFLAC

using CRC32c, Dates, MD5, SHA

# The starting code, kept only to record what it passes. It is replaced stage by stage.
include("audio.jl")
include("flac.jl")
include("flac_encode.jl")
include("tags.jl")

end
