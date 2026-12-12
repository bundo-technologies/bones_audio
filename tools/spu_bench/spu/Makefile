# SPU side of the MP3 decode bench.
# Follows PSL1GHT's spu_rules; the output ELF is embedded in the PPU binary
# with bin2s by the PPU Makefile.

.SUFFIXES:
ifeq ($(strip $(PSL1GHT)),)
$(error "Please set PSL1GHT in your environment. export PSL1GHT=<path>")
endif

include $(PSL1GHT)/spu_rules

TARGET   := bench_spu
BUILD    := build
SOURCES  := source ../common
INCLUDES := include ../common

# -O2 rather than the -Os PSL1GHT default: the bench measures decode cycles,
# so the decoder must be built the way a shipping build would be.
CFLAGS   = -O2 -Wall $(MACHDEP) $(INCLUDE)
LDFLAGS  = $(MACHDEP) -Wl,--gc-sections -Wl,-Map,$(notdir $@).map
LIBS     := -lsputhread

ifneq ($(BUILD),$(notdir $(CURDIR)))
export OUTPUT := $(CURDIR)/$(TARGET)
export VPATH  := $(foreach dir,$(SOURCES),$(CURDIR)/$(dir)) \
                 $(foreach dir,$(DATA),$(CURDIR)/$(dir))
export DEPSDIR := $(CURDIR)/$(BUILD)
export BUILDDIR := $(CURDIR)/$(BUILD)
CFILES := $(foreach dir,$(SOURCES),$(notdir $(wildcard $(dir)/*.c)))
# make's built-in LD (=ld) defeats base_rules' `LD ?= $(PREFIX)gcc`, so force
# the toolchain linker the same way the PSL1GHT samples do.
ifeq ($(strip $(CXXFILES)),)
export LD := $(CC)
endif
export OFILES := $(CFILES:.c=.o)
export INCLUDE := $(foreach dir,$(INCLUDES),-I$(CURDIR)/$(dir)) \
                  $(foreach dir,$(LIBDIRS),-I$(dir)/include) \
                  $(LIBPSL1GHT_INC) -I$(CURDIR)/$(BUILD)
export LIBPATHS := $(foreach dir,$(LIBDIRS),-L$(dir)/lib) $(LIBPSL1GHT_LIB)
export OUTPUT := $(CURDIR)/$(TARGET)
.PHONY: $(BUILD) clean

$(BUILD):
	@[ -d $@ ] || mkdir -p $@
	@$(MAKE) --no-print-directory -C $(BUILD) -f $(CURDIR)/Makefile

clean:
	@echo clean ...
	@rm -fr $(BUILD) $(OUTPUT).elf $(OUTPUT).map $(OUTPUT)

else
DEPENDS := $(OFILES:.o=.d)
$(OUTPUT).elf: $(OFILES)
-include $(DEPENDS)
endif
