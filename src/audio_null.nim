## Headless device: no hardware, no thread. The mixer still runs, so the null
## backend exercises the same cue/volume/music state as the real devices.

proc deviceOpen*(): bool = true
proc deviceClose*() = discard
proc deviceName*(): string = "null"
