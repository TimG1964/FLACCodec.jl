# Conformance

Results for the [FLAC decoder testbench](https://github.com/ietf-wg-cellar/flac-test-files) at commit `aa7b0c6cf3`, made by
`test/conformance.jl` with libFLAC 1.4.3 as the reference. "Same" means every sample equals libFLAC's.

"Recovered" is the result of `read_audio(file; damaged = :recover)`, which also warns and lists the problems.
Files 01, 02 and 09 of `faulty` decode normally. Their headers give wrong block or frame sizes, or use one-sample blocks, and FLACCodec does not rely on either.

## subset

Files any player may meet. All decode, and match their MD5.

| File | `read_audio` | Recovered |
|---|---|---|
| 01 - blocksize 4096 | 308700 frames, MD5 match, same |  |
| 02 - blocksize 4608 | 308700 frames, MD5 match, same |  |
| 03 - blocksize 16 | 308700 frames, MD5 match, same |  |
| 04 - blocksize 192 | 308700 frames, MD5 match, same |  |
| 05 - blocksize 254 | 308700 frames, MD5 match, same |  |
| 06 - blocksize 512 | 308700 frames, MD5 match, same |  |
| 07 - blocksize 725 | 308700 frames, MD5 match, same |  |
| 08 - blocksize 1000 | 308700 frames, MD5 match, same |  |
| 09 - blocksize 1937 | 308700 frames, MD5 match, same |  |
| 10 - blocksize 2304 | 309133 frames, MD5 match, same |  |
| 11 - partition order 8 | 243074 frames, MD5 match, same |  |
| 12 - qlp precision 15 bit | 218644 frames, MD5 match, same |  |
| 13 - qlp precision 2 bit | 218498 frames, MD5 match, same |  |
| 14 - wasted bits | 218101 frames, MD5 match, same |  |
| 15 - only verbatim subframes | 220254 frames, MD5 match, same |  |
| 16 - partition order 8 containing escaped partitions | 205886 frames, MD5 match, same |  |
| 17 - all fixed orders | 234514 frames, MD5 match, same |  |
| 18 - precision search | 219868 frames, MD5 match, same |  |
| 19 - samplerate 35467Hz | 353378 frames, MD5 match, same |  |
| 20 - samplerate 39kHz | 193198 frames, MD5 match, same |  |
| 21 - samplerate 22050Hz | 109266 frames, MD5 match, same |  |
| 22 - 12 bit per sample | 218666 frames, MD5 match, same |  |
| 23 - 8 bit per sample | 339973 frames, MD5 match, same |  |
| 24 - variable blocksize file created with flake revision 264 | 1102556 frames, MD5 match, same |  |
| 25 - variable blocksize file created with flake revision 264, modified to create smaller blocks | 1102793 frames, MD5 match, same |  |
| 26 - variable blocksize file created with CUETools.Flake 2.1.6 | 1101528 frames, MD5 match, same |  |
| 27 - old format variable blocksize file created with Flake 0.11 | 1133090 frames, MD5 match, same |  |
| 28 - high resolution audio, default settings | 838036 frames, MD5 match, same |  |
| 29 - high resolution audio, blocksize 16384 | 768601 frames, MD5 match, same |  |
| 30 - high resolution audio, blocksize 13456 | 768601 frames, MD5 match, same |  |
| 31 - high resolution audio, using only 32nd order predictors | 767880 frames, MD5 match, same |  |
| 32 - high resolution audio, partition order 8 containing escaped partitions | 767396 frames, MD5 match, same |  |
| 33 - samplerate 192kHz | 1539131 frames, MD5 match, same |  |
| 34 - samplerate 192kHz, using only 32nd order predictors | 1533344 frames, MD5 match, same |  |
| 35 - samplerate 134560Hz | 1077322 frames, MD5 match, same |  |
| 36 - samplerate 384kHz | 3078272 frames, MD5 match, same |  |
| 37 - 20 bit per sample | 767637 frames, MD5 match, same |  |
| 38 - 3 channels (3.0) | 168210 frames, MD5 match, same |  |
| 39 - 4 channels (4.0) | 253762 frames, MD5 match, same |  |
| 40 - 5 channels (5.0) | 251076 frames, MD5 match, same |  |
| 41 - 6 channels (5.1) | 357223 frames, MD5 match, same |  |
| 42 - 7 channels (6.1) | 405749 frames, MD5 match, same |  |
| 43 - 8 channels (7.1) | 438530 frames, MD5 match, same |  |
| 44 - 8-channel surround, 192kHz, 24 bit, using only 32nd order predictors | 2896157 frames, MD5 match, same |  |
| 45 - no total number of samples set | 336410 frames, MD5 match, same |  |
| 46 - no min-max framesize set | 282866 frames, MD5 match, same |  |
| 47 - only STREAMINFO | 232608 frames, MD5 match, same |  |
| 48 - Extremely large SEEKTABLE | 259884 frames, MD5 match, same |  |
| 49 - Extremely large PADDING | 258939 frames, MD5 match, same |  |
| 50 - Extremely large PICTURE | 265617 frames, MD5 match, same |  |
| 51 - Extremely large VORBISCOMMENT | 289972 frames, MD5 match, same |  |
| 52 - Extremely large APPLICATION | 317876 frames, MD5 match, same |  |
| 53 - CUESHEET with very many indexes | 2910025 frames, MD5 match, same |  |
| 54 - 1000x repeating VORBISCOMMENT | 433151 frames, MD5 match, same |  |
| 55 - file 48-53 combined | 2646000 frames, MD5 match, same |  |
| 56 - JPG PICTURE | 220026 frames, MD5 match, same |  |
| 57 - PNG PICTURE | 221623 frames, MD5 match, same |  |
| 58 - GIF PICTURE | 219826 frames, MD5 match, same |  |
| 59 - AVIF PICTURE | 221423 frames, MD5 match, same |  |
| 60 - mono audio | 227247 frames, MD5 match, same |  |
| 61 - predictor overflow check, 16-bit | 227247 frames, MD5 match, same |  |
| 62 - predictor overflow check, 20-bit | 227247 frames, MD5 match, same |  |
| 63 - predictor overflow check, 24-bit | 227247 frames, MD5 match, same |  |
| 64 - rice partitions with escape code zero | 187998 frames, MD5 match, same |  |

## uncommon

Valid but rare. Changes of format part-way, and streams without a header, are not supported in 0.1. They give an error, never wrong audio.

| File | `read_audio` | Recovered |
|---|---|---|
| 01 - changing samplerate | Error: unsupported: different sample rates part-way through | 163840 frames, MD5 not stored, up to the change |
| 02 - increasing number of channels | Error: unsupported: different numbers of channels part-way through | 147456 frames, MD5 not stored, up to the change |
| 03 - decreasing number of channels | Error: unsupported: different numbers of channels part-way through | 180224 frames, MD5 not stored, up to the change |
| 04 - changing bitdepth | Error: unsupported: different bit depths part-way through | 139264 frames, MD5 not stored, up to the change |
| 05 - 32bps audio | 515577 frames, MD5 match, same |  |
| 06 - samplerate 768kHz | 8049619 frames, MD5 match, same |  |
| 07 - 15 bit per sample | 518462 frames, MD5 match, same |  |
| 08 - blocksize 65535 | 465905 frames, MD5 match, same |  |
| 09 - Rice partition order 15 | 105083 frames, MD5 match, same |  |
| 10 - file starting at frame header | Error: unsupported: a FLAC stream without its header | No |
| 11 - file starting with unparsable data | Error: not a FLAC or WAV file | No |

## faulty

Damaged or contradictory files. Each gives correct audio or a clear error.

| File | `read_audio` | Recovered |
|---|---|---|
| 01 - wrong max blocksize | 101999 frames, MD5 match, same |  |
| 02 - wrong maximum framesize | 195891 frames, MD5 match, same |  |
| 03 - wrong bit depth | Error: STREAMINFO and the first frame give different bit depths | 89903 frames, MD5 match, same |
| 04 - wrong number of channels | Error: STREAMINFO and the first frame give different numbers of channels | 97391 frames, MD5 match, same |
| 05 - wrong total number of samples | Error: the last frame runs past the 39842 frames in STREAMINFO | 109487 frames, MD5 match, same |
| 06 - missing streaminfo metadata block | Error: there is no STREAMINFO block | 69743 frames, MD5 not stored, same |
| 07 - other metadata blocks preceding streaminfo metadata block | Error: STREAMINFO is not the first metadata block | 106031 frames, MD5 match, same |
| 08 - blocksize 65536 | Error: a block of 65536 samples is not allowed | 22956 frames, MD5 mismatch |
| 09 - blocksize 1 | 41519 frames, MD5 match, same |  |
| 10 - invalid vorbis comment metadata block | Error: a metadata field runs past the end of its block | 119279 frames, MD5 match, same |
| 11 - incorrect metadata block length | Error: invalid metadata block type | No |
