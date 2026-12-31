# Atari 800XL for the Papilio Retrocade — v0.1.0-retrocade (DRAFT, not published)

Port of Mark Watson's Atari800Core (XL mode) to the Retrocade (Tang Primer 20K + ESP32-S3 FPGA-Companion).
**Licence:** the core is non-commercial (Mark Watson). Publishing waits for Jack's yes and Mark Watson's permission.

## What works (benched on hardware, SRAM load)
- Boots to BASIC with the Altirra OS and Altirra BASIC (free ROMs, uploaded from the SD card or the flash slot).
- D1 disk images (.atr) from the SD card: boot, read, **write** (a sector write survives a cold start).
- 8K cartridges (.rom/.car), XEX programs (.xex), as the disk browser entries of the menu.
- ACID800 1.2 (the Atari test suite): Passed 56, Failed 1, Skipped 1. The failing test is not identified yet.
- HDMI picture, OSD menu through the Companion.

## Not benched yet
Real keyboard, joysticks / USB pads, audio, 130XE RAM (128 KB), XFD images, D2-D4, scanlines/settings. 5200 mode is a separate step.

## Files
- `atari800-retrocade.bin` bitstream, `SHA256SUMS`, synthesis/timing reports (clk_core Fmax 44 MHz vs 28.7 MHz needed, TNS 0).
- No ROMs shipped other than the Altirra defaults. Original Atari OS/BASIC ROMs are not included; users supply their own.

## Install
Load with the Papilio Loader (Cores page), put disk images in `/atari800` on the SD card (see the guide page).
