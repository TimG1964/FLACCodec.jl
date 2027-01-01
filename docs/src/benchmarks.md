# Benchmarks

Made by `julia -t 4 bench/run.jl` on 2027-01-01. PureFLAC 0.1.0-DEV, Julia 1.13.6, libFLAC 1.5.0 (`FLAC_jll` 1.5.0+0),
Intel(R) Core(TM) i5-3570K CPU @ 3.40GHz, 4 hardware threads, NT.

Both codecs run in one process, on one thread, from memory to memory, checking or storing the same CRCs and MD5. They take turns to go
first. Times are in milliseconds: the median of 7 runs, then the range. Below 1 in the last column means PureFLAC was faster.
Compilation is left out, and given separately below. The music is the CC0 [FLAC decoder testbench](https://github.com/ietf-wg-cellar/flac-test-files).

## Music, 16-bit 44.1 kHz

5 files, 59 seconds, stereo.

| | PureFLAC | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 85.3 (81.3–148.3) | 74.1 (71.6–95.7) | 1.15 |
| Decode, no MD5 | 61.2 (58.7–64.4) | 56.0 (52.6–103.5) | 1.09 |
| Encode, level 0 | 69.9 (69.2–72.2) | 63.7 (62.2–67.7) | 1.10 |
| Encode, level 5 | 175.5 (170.4–178.2) | 177.2 (172.7–199.1) | 0.99 |
| Encode, level 8 | 628.6 (602.1–648.5) | 466.6 (451.0–542.6) | 1.35 |
| 100 seeks in one file, reading a block after each | 30.3 (29.9–31.1) | 15.6 (15.2–15.7) | 1.94 |
| Open 100 times and read the header | 8.3 (7.9–11.3) | 4.1 (1.8–6.7) | 2.00 |

## Music, 24-bit 96 kHz

3 files, 25 seconds, stereo.

| | PureFLAC | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 83.2 (81.3–84.9) | 76.8 (75.4–107.9) | 1.08 |
| Decode, no MD5 | 55.2 (54.6–87.9) | 50.1 (49.3–52.7) | 1.10 |
| Encode, level 0 | 69.9 (68.9–70.7) | 83.9 (83.5–84.7) | 0.83 |
| Encode, level 5 | 160.3 (157.9–163.2) | 187.9 (184.7–190.2) | 0.85 |
| Encode, level 8 | 551.1 (537.3–606.5) | 684.5 (670.1–747.5) | 0.81 |
| 100 seeks in one file, reading a block after each | 30.1 (30.1–30.2) | 20.3 (20.0–20.9) | 1.48 |
| Open 100 times and read the header | 8.8 (8.3–11.1) | 3.6 (2.2–4.3) | 2.42 |

## Generated, 16-bit 44.1 kHz

1 files, 30 seconds, stereo.

| | PureFLAC | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 38.6 (37.9–69.3) | 34.3 (32.9–34.6) | 1.13 |
| Decode, no MD5 | 28.6 (27.7–29.8) | 25.6 (24.5–26.1) | 1.12 |
| Encode, level 0 | 31.7 (31.3–32.1) | 29.2 (29.0–30.1) | 1.08 |
| Encode, level 5 | 80.3 (80.0–83.1) | 83.7 (83.5–85.3) | 0.96 |
| Encode, level 8 | 293.0 (291.4–306.0) | 235.2 (225.8–257.1) | 1.25 |
| 100 seeks in one file, reading a block after each | 37.0 (36.4–37.4) | 12.1 (11.9–12.6) | 3.05 |
| Open 100 times and read the header | 9.8 (9.2–10.2) | 1.1 (1.0–1.5) | 9.29 |

## Generated, 24-bit 96 kHz

1 files, 15 seconds, stereo.

| | PureFLAC | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 50.2 (48.2–80.3) | 46.7 (44.3–48.3) | 1.07 |
| Decode, no MD5 | 33.7 (33.1–34.3) | 30.2 (29.6–32.0) | 1.12 |
| Encode, level 0 | 42.4 (41.7–43.4) | 51.4 (50.5–52.6) | 0.83 |
| Encode, level 5 | 97.2 (95.3–99.6) | 112.9 (111.1–114.5) | 0.86 |
| Encode, level 8 | 330.3 (326.4–336.2) | 409.3 (403.5–471.9) | 0.81 |
| 100 seeks in one file, reading a block after each | 24.1 (23.8–24.6) | 17.1 (17.0–17.5) | 1.41 |
| Open 100 times and read the header | 4.4 (3.6–9.0) | 0.9 (0.9–1.0) | 4.66 |

## Size

As a percentage of the PCM.

| | PureFLAC | libFLAC | Difference |
|---|---|---|---|
| music, 16-bit 44.1 kHz, level 0 | 58.43% | 58.43% | +0.00% |
| music, 16-bit 44.1 kHz, level 5 | 49.99% | 49.99% | -0.00% |
| music, 16-bit 44.1 kHz, level 8 | 49.60% | 49.57% | +0.05% |
| music, 24-bit 96 kHz, level 0 | 71.93% | 71.93% | -0.00% |
| music, 24-bit 96 kHz, level 5 | 69.94% | 69.94% | -0.00% |
| music, 24-bit 96 kHz, level 8 | 69.62% | 69.62% | +0.01% |
| generated, 16-bit 44.1 kHz, level 0 | 60.22% | 60.22% | +0.00% |
| generated, 16-bit 44.1 kHz, level 5 | 57.42% | 57.42% | +0.00% |
| generated, 16-bit 44.1 kHz, level 8 | 57.21% | 57.21% | +0.01% |
| generated, 24-bit 96 kHz, level 0 | 73.56% | 73.56% | +0.00% |
| generated, 24-bit 96 kHz, level 5 | 71.69% | 71.69% | +0.00% |
| generated, 24-bit 96 kHz, level 8 | 71.55% | 71.55% | +0.01% |

## Threads

Encoding at level 5. This libFLAC has no threads of its own (they came with 1.5), so only PureFLAC is shown.

| Threads | Time, ms | Speed-up |
|---|---|---|
| 1 | 160 | 1.00 |
| 2 | 78 | 2.04 |
| 4 | 54 | 2.98 |

## From file to file or memory

One minute of generated 16-bit stereo, including reading and writing files, as users see it. The `flac` program's times include starting it.

| | Time, ms |
|---|---|
| `read_audio` | 78 |
| `flac -t` | 86 |
| FLAC.jl `load` | 93 |
| `write_audio`, 1 thread | 168 |
| `flac -5` | 208 |

## Memory and first use

- Streaming through 1 minute took the process from 154 to 206 MB at its peak; through 20 minutes, from 154 to 206 MB.
- `read_audio` allocated 1.01 times the size of the samples it returned.
- In a new Julia process, `using PureFLAC` took 162 ms, and the first `read_audio` of one minute 75 ms. The second took 93 ms.
