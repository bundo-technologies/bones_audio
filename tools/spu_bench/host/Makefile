# Host-side helpers (no PS3 toolchain needed).

CC ?= gcc
CFLAGS ?= -O2 -Wall
COMMON := ../common

all: trim refcheck spu_sim

trim: trim.c $(COMMON)/dr_mp3.c $(COMMON)/dr_mp3.h
	$(CC) $(CFLAGS) -I$(COMMON) trim.c $(COMMON)/dr_mp3.c -lm -o trim

refcheck: refcheck.c $(COMMON)/dr_mp3.c $(COMMON)/dr_mp3.h
	$(CC) $(CFLAGS) -I$(COMMON) refcheck.c $(COMMON)/dr_mp3.c -lm -o refcheck

spu_sim: spu_sim.c $(COMMON)/dr_mp3.c $(COMMON)/dr_mp3.h
	$(CC) $(CFLAGS) -I$(COMMON) spu_sim.c $(COMMON)/dr_mp3.c -lm -o spu_sim

clean:
	rm -f trim refcheck spu_sim

.PHONY: all clean
