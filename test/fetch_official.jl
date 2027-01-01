# Fetch the official FLAC test files (CC0) at a fixed commit, and check each against official.sha256.
# Run:  julia test/fetch_official.jl [folder]
# The default folder is FLACCodec-official/files in the system's temporary folder, or ENV["FLACCODEC_TESTFILES"].
using Downloads, SHA
const COMMIT = "aa7b0c6cf32994c106ae517a08134c28a96ff5b2"
official_dir() = get(ENV, "FLACCODEC_TESTFILES", joinpath(tempdir(), "FLACCodec-official", "files"))
official_list() = [(l[1:64], l[67:end]) for l in eachline(joinpath(@__DIR__, "official.sha256"))]
_sha(p) = bytes2hex(open(sha256, p))
function fetch_official(dir=official_dir())
    escape(s) = join(c in "-_.~/" || isascii(c) && (isletter(c) || isdigit(c)) ? c : join("%" * uppercase(string(b; base=16, pad=2)) for b in codeunits(string(c))) for c in s)
    asyncmap(official_list(); ntasks=6) do (want, name)
        p = joinpath(dir, split(name, '/')...)
        isfile(p) && _sha(p) == want && return
        mkpath(dirname(p)); Downloads.download("https://raw.githubusercontent.com/ietf-wg-cellar/flac-test-files/$COMMIT/" * escape(name), p)
        _sha(p) == want || (rm(p); error("$name does not match its checksum"))
    end
    dir
end
abspath(PROGRAM_FILE) == @__FILE__() && println("Ready: ", fetch_official((isempty(ARGS) ? () : (ARGS[1],))...))
