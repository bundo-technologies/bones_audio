version       = "0.1.0"
author        = "Folou"
description   = "Deterministic audio interface for the Stardew Valley PS3 port"
license       = "GPL-3.0-or-later"
srcDir        = "src"
requires      "nim >= 2.2.0"
skipDirs      = @["build"]

task test, "Run the headless audio checks":
  exec "nim c -r --hints:off --warnings:off -d:bonesAudioNull --path:src -o:build/tests/t_audio tests/t_audio.nim"

task desktop, "Compile the desktop backend on the host":
  exec "make -f src/desktop/Makefile"

task testdesktop, "Build and smoke-test the desktop backend (SKIP without a device)":
  exec "make -f src/desktop/Makefile test"
