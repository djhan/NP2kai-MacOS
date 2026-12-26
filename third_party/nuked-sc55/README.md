# Embedded Nuked SC-55

Upstream: https://github.com/nukeykt/Nuked-SC55
Pinned commit: 9c98ab97b8d7b1af841845bbd65c4d2371f33ad0
License: GPL-2.0-or-later; see LICENSE. Copyright headers are retained.

Only source/header files needed by the emulation core are vendored. No ROMs,
SDL/RtMidi, LCD artwork, or upstream executable are included.

Local changes dated 2026-09-07:

- `core/mcu.cpp`: replace standalone SDL audio/thread/main/ROM file loader with
  the serialized `X68SC55_*` API; retain wave unscrambling and MCU peripheral
  behavior; stub write-only LCD display functions; reset RAM, UART, analog and
  timer state; bound UART writes and render work; silence repeated error traps;
  provide an explicit analog-pin fallback required by the host compiler.
- `core/mcu.cpp` (2026-12-06): `X68SC55_Render` passes its output through a one-pole
  high-pass at about 5 Hz, reset with the module. The emulated DAC idles at a constant
  1/64 full-scale offset, which the real module's coupling capacitors remove; left in,
  every host buffer gap made it a steady low buzz.
- `core/mcu.cpp`, `core/submcu.cpp` (2026-12-26): compile out `printf`, because rendering now
  runs in the real-time audio thread.
- `core/mcu.h`: replace SDL atomic button type with a worker-owned integer.
- `core/submcu.cpp`: remove an unused SDL audio include.
- `core/mcu_timer.h`: expose the existing timer reset function.
- Other upstream files are unchanged.

The bridge is single-instance and not internally thread-safe: `macsc55.m` serializes all
calls with one lock. It renders stereo float audio at 64 kHz,
matching the upstream original-SC-55 output. Core files use -O2 in Debug as well
as Release because instruction-by-instruction emulation is time-sensitive.

Only SC-55 mk1 ROM sets are offered by this integration. Program ROM2 accepts
256 or 512 KiB as upstream does. Files are checked by name, size and nonempty
contents, not by a known-ROM hash catalogue. Never add firmware to this directory.

Host tests in this repository: `sh tests/macos_audio/run.sh`. The `tests/sc55` commands below
belong to the MPX68K project this copy came from.

Validation: `make -C tests/sc55` tests invalid sizes, reset determinism, rendering
and UART backpressure using synthetic firmware with address/undefined sanitizers.
It cannot establish Roland firmware compatibility or audible correctness.

On macOS, `sh tests/sc55/run-host-tests.sh` additionally checks folder validation,
AVAudioEngine start/stop, pause/resume and reconfiguration with silent synthetic
firmware. This needs an available audio output device.

Real-ROM validation (2026-09-07): user-supplied SC-55 v1.21 passed note-on/off
waveform checks and reset reproducibility. Cold boot needs more than the original
one-second warmup; the host now advances four emulated seconds before accepting
MIDI. The optional check subtracts DC before measuring RMS, so a DC offset cannot
be mistaken for a sounding note:

```
make -C tests/sc55 rom ROM_DIR='/path/to/your/SC-55 ROM folder'
```

The macOS app's folder selection, test-note action and saved-folder restoration
were also exercised with this ROM set. No ROM files are stored in the repository.

Timing (NP2kai, 2026-12-26): the host renders directly in the `AVAudioSourceNode` callback, so no
audio is queued ahead. MIDI bytes reach the callback through a lock-free ring buffer. The core is
guarded by a lock that the callback only tries; it outputs silence while the worker loads ROMs or
resets. The former three 512-frame buffers (24 ms) are gone. See `Docs/audio_dropout_fix.md`.
