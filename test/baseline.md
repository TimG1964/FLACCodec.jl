# What the starting code passed

Recorded before any change, on Julia 1.13.6, with libFLAC 1.4.3 (`FLAC_jll` 1.4.4+0) as the reference.

| Check | Result |
|---|---|
| Official `subset`, 64 files | 64 decode, MD5 and libFLAC agree |
| Official `uncommon`, 11 files | 01, 05-09 decode; 01 ignores its changes of sample rate; 02-04, 10 and 11 give unhelpful errors |
| Official `faulty`, 11 files | 01, 02, 07 and 09 decode; 08 (block of 65536) is wrongly accepted; 10 gives a `BoundsError`; the rest give errors |
| Reference encodes, we decode | all of 4, 8, 12, 15, 16, 20, 24, 32 bits with 1, 2 and 8 channels |
| We encode, reference decodes | 16 and 24 bits only |
| CRCs, reserved bits, negative shift | not checked |
