---
title: Atari 800XL
---
# Atari 800XL core (DRAFT)

Runs on the Papilio Retrocade, based on Mark Watson's Atari800Core. Non-commercial licence.

## Quick start
1. Load the **Atari 800XL** core with the Papilio Loader.
2. Copy `.atr` / `.xex` / `.rom` files to the SD card, folder `/atari800`.
3. Open the menu with Select+Start (or the OSD key), pick **Disk 1**, choose an image. Use **Cartridge** for `.rom/.car`, **XEX** for `.xex`.
4. **Cold start** in the menu boots the new image. Disk writes go straight to the image on the SD card.

## ROMs
The core ships with the free Altirra OS and Altirra BASIC. To use the original Atari ROMs, upload your own through the OS/BASIC menu entries.

## Status
Tested: BASIC, ATR boot and write, cartridge, XEX, ACID800 (56 pass, 1 fail). Not yet tested: keyboard, joysticks, audio, 130XE RAM, XFD, D2-D4. 5200 mode is not part of this release.
