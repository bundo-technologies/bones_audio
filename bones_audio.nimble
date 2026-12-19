version       = "0.1.0"
author        = "Folou"
description   = "Deterministic audio interface for the Stardew Valley PS3 port"
license       = "GPL-3.0-or-later"
srcDir        = "src"
requires      "nim >= 2.2.0"
skipDirs      = @["build"]

task test, "Run the headless audio checks":
  exec "nim c -r --hints:off --warnings:off -d:bonesAudioNull --path:src -o:build/tests/t_audio tests/t_audio.nim"

task mixertest, "Run the mixer checks on the host (WAV, resample, render)":
  exec "nim c -r --hints:off --warnings:off -d:bonesAudioDesktop --path:src -o:build/tests/t_mixer tests/t_mixer.nim"

task musictest, "Run the MP3 streaming checks (needs ffmpeg)":
  exec "nim c -r --hints:off --warnings:off -d:bonesAudioDesktop --path:src -o:build/tests/t_music tests/t_music.nim"

task desktop, "Build the desktop backend on the host":
  exec "make -f src/desktop/Makefile"

task testdesktop, "Build and smoke-test the desktop backend (SKIP without a device)":
  exec "make -f src/desktop/Makefile test"

task testskip, "Check the desktop SKIP path deterministically":
  exec "make -f src/desktop/Makefile testskip"

task abi, "List the exported ba_* C ABI symbols":
  exec "make -f src/desktop/Makefile symbols"

task desktopcheck, "Type-check the desktop device sources":
  exec "nim check --hints:off --warnings:off -d:bonesAudioDesktop --path:src src/bones_audio.nim"

task wincheck, "Type-check the Windows device sources (compile-only)":
  exec "nim check --hints:off --warnings:off --os:windows -d:bonesAudioDesktop --path:src src/bones_audio.nim"

task ps3check, "Type-check the PS3 cellAudio source":
  exec "make -f src/ps3/Makefile.ps3"
