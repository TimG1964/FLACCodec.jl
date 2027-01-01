# Benchmarks

Made by `julia -t 4 bench/run.jl` on 2027-01-01. FLACCodec 0.1.0-DEV, Julia 1.13.6, libFLAC 1.5.0 (`FLAC_jll` 1.5.0+0),
Intel(R) Core(TM) i5-3570K CPU @ 3.40GHz, 4 hardware threads, NT.

Both codecs run in one process, on one thread, from memory to memory, checking or storing the same CRCs and MD5. They take turns to go
first. Times are in milliseconds: the median of 7 runs, then the range. Below 1 in the last column means FLACCodec was faster.
libFLAC is given samples already interleaved, as it needs; that is not counted. Compilation is left out, and given separately below. The music is the CC0 [FLAC decoder testbench](https://github.com/ietf-wg-cellar/flac-test-files).

## Music, 16-bit 44.1 kHz

5 files, 59 seconds, stereo.

| | FLACCodec | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 75.8 (72.6–88.5) | 67.9 (64.3–115.0) | 1.12 |
| Decode, no MD5 | 55.1 (52.7–67.0) | 51.8 (46.5–56.7) | 1.07 |
| Encode, level 0 | 66.8 (63.5–69.4) | 60.0 (57.7–63.5) | 1.11 |
| Encode, level 5 | 167.9 (161.8–173.6) | 168.4 (159.5–183.1) | 1.00 |
| Encode, level 8 | 603.8 (567.1–649.2) | 472.2 (427.9–508.2) | 1.28 |
| 100 seeks in one file, reading a block after each | 28.6 (28.3–29.2) | 14.8 (14.6–15.5) | 1.93 |
| Open 100 times and read the header | 7.9 (7.6–10.4) | 3.6 (1.6–5.1) | 2.21 |

## Music, 24-bit 96 kHz

3 files, 25 seconds, stereo.

| | FLACCodec | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 78.1 (77.6–79.1) | 73.4 (72.3–100.8) | 1.06 |
| Decode, no MD5 | 52.3 (52.2–101.4) | 48.0 (47.1–54.6) | 1.09 |
| Encode, level 0 | 68.9 (65.6–74.1) | 84.1 (80.5–88.5) | 0.82 |
| Encode, level 5 | 160.0 (150.3–342.0) | 191.1 (181.6–319.7) | 0.84 |
| Encode, level 8 | 511.0 (510.3–522.7) | 638.2 (636.4–653.5) | 0.80 |
| 100 seeks in one file, reading a block after each | 28.1 (28.1–31.5) | 19.0 (18.9–20.0) | 1.48 |
| Open 100 times and read the header | 7.9 (7.7–8.2) | 3.6 (2.1–5.5) | 2.21 |

## Generated, 16-bit 44.1 kHz

1 file, 30 seconds, stereo.

| | FLACCodec | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 35.8 (35.5–64.8) | 32.0 (31.6–33.4) | 1.12 |
| Decode, no MD5 | 26.7 (26.5–27.8) | 24.1 (23.4–52.3) | 1.11 |
| Encode, level 0 | 29.6 (29.4–31.6) | 28.0 (27.9–28.4) | 1.06 |
| Encode, level 5 | 76.9 (76.6–92.9) | 79.9 (79.2–94.5) | 0.96 |
| Encode, level 8 | 278.8 (276.5–290.3) | 217.1 (214.2–252.7) | 1.28 |
| 100 seeks in one file, reading a block after each | 34.7 (34.5–35.7) | 11.5 (11.5–11.6) | 3.00 |
| Open 100 times and read the header | 7.9 (7.3–8.1) | 0.9 (0.9–1.0) | 8.59 |

## Generated, 24-bit 96 kHz

1 file, 15 seconds, stereo.

| | FLACCodec | libFLAC | Ratio |
|---|---|---|---|
| Decode, with MD5 | 46.9 (46.2–75.5) | 43.2 (42.8–46.1) | 1.08 |
| Decode, no MD5 | 31.3 (30.9–33.4) | 28.0 (27.7–32.0) | 1.12 |
| Encode, level 0 | 43.0 (40.7–44.5) | 52.5 (48.9–53.4) | 0.82 |
| Encode, level 5 | 93.9 (92.4–103.4) | 110.6 (106.0–125.3) | 0.85 |
| Encode, level 8 | 322.9 (309.4–342.3) | 388.7 (385.4–411.6) | 0.83 |
| 100 seeks in one file, reading a block after each | 23.3 (23.2–25.6) | 16.4 (16.4–17.3) | 1.42 |
| Open 100 times and read the header | 8.0 (7.3–9.1) | 0.9 (0.9–1.0) | 8.92 |

## Size

As a percentage of the PCM.

| | FLACCodec | libFLAC | Difference |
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

Encoding one minute at level 5. Times as above.

| Threads | FLACCodec | libFLAC | Ratio |
|---|---|---|---|
| 1 | 158.9 (153.7–218.1) | 161.3 (160.0–179.0) | 0.99 |
| 2 | 85.0 (76.6–100.6) | 97.1 (84.2–164.3) | 0.88 |
| 4 | 58.0 (54.7–70.3) | 52.3 (48.8–79.3) | 1.11 |

## From file to file or memory

One minute of generated 16-bit stereo, including reading and writing files, as users see it. The `flac` program's times include starting it.

| | Time, ms |
|---|---|
| `read_audio` | 74 |
| `flac -t` | 83 |
| FLAC.jl `load` | 86 |
| `write_audio`, 1 thread | 160 |
| `flac -5` | 203 |

## Memory and first use

- Streaming through 1 minute took the process from 154 to 206 MB at its peak; through 20 minutes, from 154 to 206 MB.
- `read_audio` allocated 1.01 times the size of the samples it returned.
- In a new Julia process, `using FLACCodec` took 162 ms, and the first `read_audio` of one minute 73 ms. The second took 89 ms.
