/*
 * miniaudio single-header implementation for the desktop backend.
 *
 * The PS3 build compiles miniaudio-ps3's own implementation TU; on the hosts
 * (Linux/macOS/Windows) this is the equivalent. Keeping it separate from
 * audio.c means audio.c is compiled with the project's warnings and this file
 * with miniaudio's.
 */
#define MA_IMPLEMENTATION
#include "miniaudio.h"
