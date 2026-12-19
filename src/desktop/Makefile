# Build the bones_audio desktop backend on the host (no PSL1GHT).
#
#   make -f src/desktop/Makefile          # Nim backend library + dr_mp3
#   make -f src/desktop/Makefile symbols  # list the ba_* entry points
#   make -f src/desktop/Makefile test     # smoke test (SKIP without a device)
#   make -f src/desktop/Makefile testskip # deterministic SKIP-path check
#   BA_AUDIO_DEVICE=alsa make -f src/desktop/Makefile test   # force a backend
#
# The backend is Nim: the shared mixer and the device probe (PulseAudio, ALSA,
# JACK, OSS on Linux; WASAPI, DirectSound, WinMM on Windows) live in src/.
# The only C is the vendored dr_mp3 decoder in tools/spu_bench/common.

HERE := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))

NIM           ?= nim
CC            ?= cc
NM            ?= nm
SRC           := $(HERE)/..
OBJ           := $(HERE)/../../build/desktop
NIM_SOURCES   := $(wildcard $(SRC)/*.nim) $(wildcard $(SRC)/devices/*.nim)
DRMP3         := $(SRC)/../tools/spu_bench/common/dr_mp3.c
LIB           := $(OBJ)/libbonesaudio.a
SMOKE         := $(OBJ)/desktop_smoke
SMOKE_SKIP    := $(OBJ)/desktop_smoke_skip

NIMFLAGS := -d:release -d:bonesAudioDesktop --path:$(SRC) \
            --hints:off --warnings:off

all: $(LIB)

$(LIB): $(NIM_SOURCES) | $(OBJ)
	$(NIM) c --app:staticLib --noMain $(NIMFLAGS) -o:$@ $(SRC)/bones_audio.nim

$(OBJ)/dr_mp3.o: $(DRMP3) | $(OBJ)
	$(CC) -O2 -w -c $< -o $@

$(SMOKE): $(HERE)/../../tests/desktop_smoke.c $(LIB) $(OBJ)/dr_mp3.o | $(OBJ)
	$(CC) -O2 -g -Wall -Wextra -Werror -I$(HERE)/../../bindings \
	  -o $@ $< $(LIB) $(OBJ)/dr_mp3.o -ldl -lpthread -lm

$(SMOKE_SKIP): $(HERE)/../../tests/desktop_smoke.c $(LIB) $(OBJ)/dr_mp3.o | $(OBJ)
	$(CC) -O2 -g -Wall -Wextra -Werror -DBA_SMOKE_FORCE_SKIP \
	  -I$(HERE)/../../bindings -o $@ $< $(LIB) $(OBJ)/dr_mp3.o \
	  -ldl -lpthread -lm

$(OBJ):
	mkdir -p $(OBJ)

mixertest: | $(OBJ)
	$(NIM) c -r --hints:off --warnings:off -d:bonesAudioDesktop \
	  --path:$(SRC) -o:$(OBJ)/t_mixer $(HERE)/../../tests/t_mixer.nim

musictest: | $(OBJ)
	$(NIM) c -r --hints:off --warnings:off -d:bonesAudioDesktop \
	  --path:$(SRC) -o:$(OBJ)/t_music $(HERE)/../../tests/t_music.nim

symbols: $(LIB)
	$(NM) -g --defined-only $(LIB) | \
	  awk '$$2 ~ /^[TDB]$$/ && $$3 ~ /^ba_/ { print $$3 }' | sort

# The smoke test exits 77 when no audio device can be opened (headless CI or
# a box without a sound server). That is a clean skip, not a failure.
test: $(SMOKE)
	@$(SMOKE); rc=$$?; \
	if [ $$rc -eq 77 ]; then \
	  echo "desktop backend: SKIP (no audio device)"; exit 0; \
	elif [ $$rc -ne 0 ]; then \
	  exit $$rc; \
	fi; \
	echo "desktop backend: smoke OK"

# Deterministic check of the skip path used by CI boxes without a sound card.
testskip: $(SMOKE_SKIP)
	@$(SMOKE_SKIP); rc=$$?; \
	if [ $$rc -ne 77 ]; then \
	  echo "desktop backend: skip path FAILED (exit $$rc)"; exit 1; \
	fi; \
	echo "desktop backend: skip path OK"

clean:
	rm -rf $(OBJ)

.PHONY: all symbols mixertest musictest test testskip clean
