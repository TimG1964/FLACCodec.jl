"""
    AudioFormatError <: Exception

The input is damaged, unsupported, or not audio. Fields: `reason::String`, and `offset`, the byte position from zero where
it was found, or `nothing`. This is the only exception caused by the content of an input.

Wrong calls, such as a value too large for `bits` or an existing file without `overwrite`, throw `ArgumentError`. Errors
from the operating system pass through unchanged.
"""
struct AudioFormatError <: Exception
    reason::String
    offset::Union{Nothing,Int64}
end
AudioFormatError(reason) = AudioFormatError(reason, nothing)
function Base.showerror(io::IO, e::AudioFormatError)
    print(io, "AudioFormatError: ", e.reason)
    e.offset === nothing || print(io, " (at byte ", e.offset, ")")
end

# Kept out of line so that the checks in fast loops stay small.
@noinline badformat(reason, offset=nothing) = throw(AudioFormatError(reason, offset))
