# PPU side of the MP3 decode bench.
# Builds the SPU decoder, embeds its ELF with bin2s, links the driver with
# -llv2 (no other new library), and produces a .self for RPCS3/hardware.

.SUFFIXES:
ifeq ($(strip $(PSL1GHT)),)
$(error "Please set PSL1GHT in your environment. export PSL1GHT=<path>")
endif

include $(PSL1GHT)/ppu_rules

TARGET   := spu_bench
BUILD    := build
SOURCES  := source ../common
DATA     := data
INCLUDES := include ../spu/include ../common

CFLAGS   = -O2 -Wall -mcpu=cell $(MACHDEP) $(INCLUDE)
LDFLAGS  = $(MACHDEP) -Wl,-Map,$(notdir $@).map
LIBS     := -llv2 -lm

ifneq ($(BUILD),$(notdir $(CURDIR)))
export OUTPUT := $(CURDIR)/$(TARGET)
export VPATH  := $(foreach dir,$(SOURCES),$(CURDIR)/$(dir)) \
                 $(foreach dir,$(DATA),$(CURDIR)/$(dir))
export DEPSDIR := $(CURDIR)/$(BUILD)
export BUILDDIR := $(CURDIR)/$(BUILD)
CFILES := $(foreach dir,$(SOURCES),$(notdir $(wildcard $(dir)/*.c)))
# The ELF and a real MP3 are both embedded, so the .self runs in RPCS3 with
# no file system access. BENCH_MP3 points at a music file from the user's own
# extraction; the copy is gitignored and never committed.
BENCH_MP3 ?= /home/folou/Container/projects/Stardew-Valley-PS3/build/audio/music/spring1.mp3
# A short excerpt keeps the ELF's data segment small: RPCS3 failed to lock a
# process image carrying the whole 4.7 MB track. Override with BENCH_FRAMES.
BENCH_FRAMES ?= 600
BINFILES := spu.bin music.mp3
ifeq ($(strip $(CPPFILES)),)
export LD := $(CC)
endif
export OFILES := $(addsuffix .o,$(BINFILES)) $(CFILES:.c=.o)
export INCLUDE := $(foreach dir,$(INCLUDES),-I$(CURDIR)/$(dir)) \
                  $(foreach dir,$(LIBDIRS),-I$(dir)/include) \
                  $(LIBPSL1GHT_INC) -I$(CURDIR)/$(BUILD)
export LIBPATHS := $(foreach dir,$(LIBDIRS),-L$(dir)/lib) $(LIBPSL1GHT_LIB)
export OUTPUT := $(CURDIR)/$(TARGET)
.PHONY: $(BUILD) clean bin

$(BUILD): bin
	@[ -d $@ ] || mkdir -p $@
	@$(MAKE) --no-print-directory -C $(BUILD) -f $(CURDIR)/Makefile

bin:
	@$(MAKE) --no-print-directory -C ../spu
	@[ -d $(DATA) ] || mkdir -p $(DATA)
	@cp ../spu/bench_spu.elf $(DATA)/spu.bin
	@if [ ! -f "$(BENCH_MP3)" ]; then \
	   echo "BENCH_MP3 missing: $(BENCH_MP3)" >&2; \
	   echo "set BENCH_MP3=/path/to/file.mp3" >&2; exit 1; fi
	@$(MAKE) --no-print-directory -C ../host trim
	@../host/trim "$(BENCH_MP3)" $(DATA)/music.mp3 $(BENCH_FRAMES)

clean:
	@echo clean ...
	@$(MAKE) --no-print-directory -C ../spu clean
	@rm -fr $(BUILD) $(OUTPUT).elf $(OUTPUT).self $(OUTPUT).map \
	       $(DATA)/spu.bin $(DATA)/music.mp3 $(DATA)/spu_bin.h \
	       $(DATA)/music_mp3.h

else
DEPENDS := $(OFILES:.o=.d)
$(OUTPUT).self: $(OUTPUT).elf
$(OUTPUT).elf: $(OFILES)

%.bin.o: %.bin
	@echo $(notdir $<)
	@$(bin2o)

-include $(DEPENDS)
endif
