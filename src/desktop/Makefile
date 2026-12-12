# Build the bones_audio desktop backend on the host (no PSL1GHT).
#
#   make -f src/desktop/Makefile          # compile audio.c + miniaudio impl
#   make -f src/desktop/Makefile symbols  # list the ba_* entry points
#   make -f src/desktop/Makefile test     # smoke test (SKIP without a device)
#   MINIAUDIO_DIR=/path/to/miniaudio make -f src/desktop/Makefile
#
# The desktop backend is a fork of src/ps3/audio.c that opens miniaudio's
# default device (ALSA/PulseAudio on Linux, CoreAudio on macOS, WASAPI on
# Windows) instead of the PS3 cellAudio port. Resource limits are unchanged:
# 64 cues x 4 variants, 24 voices, 48 kHz stereo f32.

HERE := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))

MINIAUDIO_DIR ?= $(HERE)/../../../../sources/miniaudio
CC            ?= cc
NM            ?= nm
OBJ           := $(HERE)/../../build/desktop

CFLAGS := -O2 -g -Wall -Wextra -Werror \
          -I$(HERE) -I$(HERE)/../../bindings -I$(MINIAUDIO_DIR)
LDLIBS := -ldl -lpthread -lm
OBJS   := $(OBJ)/audio.o $(OBJ)/miniaudio_impl.o

all: $(OBJS)

$(OBJ)/audio.o: $(HERE)/audio.c $(HERE)/audio.h $(HERE)/../../bindings/audio.h | $(OBJ)
	$(CC) $(CFLAGS) -c $< -o $@

# miniaudio's single-header implementation is third-party code: compile it
# without the project's warning-as-error policy.
$(OBJ)/miniaudio_impl.o: $(HERE)/miniaudio_impl.c $(MINIAUDIO_DIR)/miniaudio.h | $(OBJ)
	$(CC) -O2 -w -I$(MINIAUDIO_DIR) -c $< -o $@

$(OBJ):
	mkdir -p $(OBJ)

$(OBJ)/desktop_smoke: $(HERE)/../../tests/desktop_smoke.c $(OBJS)
	$(CC) $(CFLAGS) -o $@ $< $(OBJS) $(LDLIBS)

symbols: $(OBJ)/audio.o
	$(NM) -g --defined-only $(OBJ)/audio.o | awk '$$2 ~ /^[TDB]$$/ { print $$3 }' | sort

# The smoke test exits 77 when no audio device can be opened (headless CI or
# a box without ALSA/Pulse). That is a clean skip, not a failure.
test: $(OBJ)/desktop_smoke
	@$(OBJ)/desktop_smoke; rc=$$?; \
	if [ $$rc -eq 77 ]; then \
	  echo "desktop backend: SKIP (no audio device)"; exit 0; \
	elif [ $$rc -ne 0 ]; then \
	  exit $$rc; \
	fi; \
	echo "desktop backend: smoke OK"

# Deterministic check of the skip path used by CI boxes without a sound card.
testskip:
	$(CC) $(CFLAGS) -DBA_SMOKE_FORCE_SKIP -o $(OBJ)/desktop_smoke_skip \
	  $(HERE)/../../tests/desktop_smoke.c $(OBJS) $(LDLIBS)
	@$(OBJ)/desktop_smoke_skip; rc=$$?; \
	if [ $$rc -ne 77 ]; then \
	  echo "desktop backend: skip path FAILED (exit $$rc)"; exit 1; \
	fi; \
	echo "desktop backend: skip path OK"

clean:
	rm -rf $(OBJ)

.PHONY: all symbols test testskip clean
