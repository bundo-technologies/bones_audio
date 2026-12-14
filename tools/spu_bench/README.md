# SPU MP3 decode bench

Standalone measurement of moving the music decode from the PPU to one SPU.
The question: **can dr_mp3 (minimp3) decode MP3 on an SPU fast enough, with
acceptable quality?**

Nothing here is linked into the game; the bench is self-contained under
`tools/spu_bench/`.

## Status (read this first)

| | |
|---|---|
| **Algorithm: proven** | `host/spu_sim.c` runs the *same* SPU decode loop on the host (memcpy instead of MFC). On the 600-frame excerpt it produces PCM identical to the reference: `0x425288fcd2cdfe47`, 1,382,400 samples. |
| **SPU runtime: blocked** | In RPCS3 the binary boots, resolves imports and starts the SPU group (`MARK 6`), but the SPU thread never enters the decode loop (`LOOP enter` never reaches the marker file) and never signals. |
| **Decision: pending hardware** | RPCS3 cycles are not hardware cycles, so the realtime factor can only be decided on a PS3. The bench is stopped until one is available. |

In one line: **the decoder and the loop are correct; what is missing is the SPU
runtime integration, and the cycle gate needs a console.**

## What it does

1. The **SPU** program decodes a real MP3 with dr_mp3's decoder core
   (`drmp3dec_decode_frame`, the same code the game runs on the PPU today).
   Bitstream and PCM live in main memory; the SPU pulls and pushes them with
   MFC DMA (`tag 0` = bitstream in, `tag 1` = PCM out, `tag 2` = params and
   control block), chunks capped at 16 KB and 16-byte aligned.
2. Everything the decoder touches is static local store: 32 KB bitstream
   staging, 16 KB PCM staging, decoder state, stack. No `malloc`, no libc.
3. The **PPU** driver embeds the SPU ELF and the MP3 with `bin2s`, runs the
   SPU, then decodes the same file on the PPU with the same dr_mp3 and
   compares sample by sample (bit-exactness, max absolute error, SNR).
4. Cycles come from the SPU decrementer (`spu_read_decrementer`) around each
   decode call, so the report gives `cycles/frame` and a realtime factor for
   a 24 ms frame (1152 samples at 48 kHz).

## Layout

```
common/dr_mp3.{h,c}   dr_mp3 0.7.3 core extracted verbatim from
                      miniaudio 0.11.25 (public domain / MIT-0)
spu/                  SPU decoder (PSL1GHT spu_rules)
ppu/                  PPU driver + dr_mp3 reference decode, and package.sh
probe/                tiny boot-sanity binary (same build chain)
host/refcheck.c       host reference decode (validates the extraction)
host/spu_sim.c        host simulation of the SPU loop (the algorithm proof)
host/trim.c           cuts the embedded MP3 to BENCH_FRAMES
```

## Build

```sh
export PS3DEV=/path/to/ps3dev
export PSL1GHT=$PS3DEV
export BENCH_MP3=/path/to/music/spring1.mp3   # from your own extraction

cd tools/spu_bench/ppu
make                 # builds ../spu first, trims the MP3, links the app
./package.sh         # optional: installable .pkg + staged app folder
```

Products: `ppu/spu_bench.elf`, `ppu/spu_bench.self`, `ppu/spu_bench.fake.self`,
and from `package.sh` a staged `PARAM.SFO` + `USRDIR/EBOOT.BIN` plus a `.pkg`.

`BENCH_MP3` defaults to the game checkout's `build/audio/music/spring1.mp3`,
and `BENCH_FRAMES` (default 600) trims it to an excerpt: embedding the whole
4.7 MB track produced a multi-megabyte data segment.

`make clean` removes the SPU build, the staged `data/*`, and both binaries.
The staged MP3 and the SPU ELF are gitignored and never committed.

Host helpers (no PS3 toolchain needed):

```sh
make -C tools/spu_bench/host        # trim, refcheck, spu_sim
```

## Run

RPCS3, in order of preference:

1. **`.pkg`** — install `SPUBENCH0-01.00.pkg`, then launch it from the XMB.
   This is the layout the game uses and the most reliable path.
2. **`.fake.self`** — `Boot → Boot executable (self/elf)` →
   `ppu/spu_bench.fake.self`. Never the plain `.self`: that one is a CEX
   (`make_self`) binary and aborts without a PARAM.SFO.
3. **`.elf`** — `Boot → Boot executable` → `ppu/spu_bench.elf`.

The MP3 is embedded, so no file access is needed. Output goes to the tty and,
for diagnostics, to `/dev_hdd0/tmp/spu_bench.txt` (and `spu_bench_mark.txt` for
boot markers). Grep the RPCS3 log with:

```sh
grep -a "bench:\|MARK\|poll:\|diag:\|LOOP\|frames \|cycles\|snr" RPCS3.log
```

On a shell (PPU binary with args), `./spu_bench.elf file.mp3` overrides the
embedded track.

### Where the RPCS3 run stops

The current binary reaches `MARK 6 group started` and prints
`bench: spu running, polling the control block`, but the marker file never
receives `LOOP enter`: the SPU thread does not reach its entry point (or never
starts). That is a runtime-integration issue, not a decoder issue, which the
host simulation already rules out. Debugging it further is on hold; the bench
resumes when a console is available for the real cycle gate.

## Static footprint (measured, `spu-size` / `spu-nm`)

| Item | Bytes |
|---|---|
| `.text` | 38,752 |
| `.data` (rodata) | 800 |
| `s_in` bitstream staging | 32,768 |
| `s_out` PCM staging | 16,384 |
| `s_dec` decoder state | 22,904 |
| control + params + info | 244 |
| **Total** | **~112 KB** |

That is **44 % of the 256 KB local store**, leaving room for a real ring
buffer, a second decoder instance, or mixing work.

## Host reference decode (measured)

Same dr_mp3 core, x86-64 with hardware FPU.

Full track (`spring1.mp3`):

| Metric | Value |
|---|---|
| bytes | 4,725,165 |
| frames | 9,844 |
| samples (s16, stereo) | 22,680,576 |
| samples/frame | 1,152 |
| peak abs | 19,162 |
| FNV-1a64 of PCM | `0x14959ae70a367f99` |

Embedded excerpt (`BENCH_FRAMES=600`, what the device binary carries):

| Metric | Value |
|---|---|
| bytes | 288,045 |
| frames | 600 |
| samples (s16, stereo) | 1,382,400 |
| samples/frame | 1,152 |
| peak abs | 11,731 |
| FNV-1a64 of PCM | `0x425288fcd2cdfe47` |

`host/spu_sim` reproduces the excerpt hash exactly through the SPU loop, so
the loop is bit-exact by construction. This also proves the extracted core is
intact and 64-bit clean.

## Device run (stopped, pending hardware)

When a console run exists, the report looks like:

```
frames            SPU N   PPU 600
samples           SPU M (decoded D)  PPU 1382400
samples/frame     1152 (ref 1152)
cycles total      ...
cycles decode     ...
cycles max frame  ...
bytes consumed    ... of 288045
frames bad        ...  status 1
compared samples  ...
differing samples ... (x%)
max abs error     ...
snr               ... dB  (bit-exact?)
cycles/frame avg  ...
worst frame       ... x realtime (24 ms @ 3.2 GHz)
```

### Interpreting the numbers

- **Frame budget**: 1152 samples at 48 kHz = 24 ms of audio. One SPU at
  3.2 GHz has ~76.8 M cycles in that window; a frame is realtime-safe if
  `cycles max frame` stays well under it.
- **RPCS3 cycles are not hardware cycles.** RPCS3 emulates SPU behaviour, not
  timing. Treat its decrementer as a bound. The decision number is the one
  from a real PS3; the counter is instrumented for that (`cycles_total`,
  `cycles_decode`, `cycles_max_frame`).
- **Quality**: `max abs error 0` means the SPU produced bit-identical PCM to
  the PPU reference. Any difference comes from soft-float rounding on the SPU
  (no FPU); the acceptance bar is SNR ≥ 90 dB and a negligible maximum error.

## Decision rule

If `worst frame` is comfortably below 1.0× realtime on hardware, dr_mp3 on an
SPU is viable and the PPU decode can move off the game thread. If a single
frame approaches or exceeds 24 ms, the answer is a fixed-point decoder
(libmad, or Helix if its licence is resolved) — not more optimisation of a
float decoder on a unit without an FPU.

## Caveats

- The output area fills linearly, not as a wrap-around ring, because the PCM
  is compared after the SPU finishes. Once the area is full the decoder keeps
  running so cycle totals still cover the whole track.
- The SPU build uses `-O2` (not PSL1GHT's `-Os`) so the numbers reflect a
  shipping-style build.
- `dr_mp3` here is the decoder core only; the streaming API is compiled but
  discarded by `--gc-sections`.
