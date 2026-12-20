# Test emulator

Runs Phoenix OS outside Minecraft so changes can be checked quickly. It boots
CC:Tweaked's real `bios.lua` and ROM in a Lua 5.2 runtime, fakes the screen,
disk, timers, http, monitors, printers, drives and modems (wireless and cable),
and saves screenshots as PNG files.

Time is virtual, so a test that "waits" 5 seconds finishes instantly.

## Setup

The tests expect these repositories **next to this one** (in the same folder):

```
parent/
  phoenix-os/            (this repository)
  emberstorephoenixos/   (MADDXSTUDIOS/EmberStorePhoenixOS: the Store's apps and list)
  phoenix-music/         (MADDXSTUDIOS/phoenix-music: used by the Store packing test)
  CC-Tweaked/            (the CC:Tweaked ROM)
```

```
pip install lupa pillow
git clone --depth 1 --branch v1.21.1-1.120.2 https://github.com/cc-tweaked/CC-Tweaked
git clone https://github.com/MADDXSTUDIOS/EmberStorePhoenixOS emberstorephoenixos
git clone https://github.com/MADDXSTUDIOS/phoenix-music
export CC_LUA=$PWD/CC-Tweaked/projects/core/src/main/resources/data/computercraft/lua
```

(`EMBER_STORE=` and `PHOENIX_MUSIC=` point somewhere else if they aren't siblings.)

Before running anything, rebuild the file list (the repair and update checks
compare against it): `python3 tools/mkmanifest.py`

## Run the tests

| Test | What it covers |
|---|---|
| `test_phoenix.py [shots/]` | The main suite (500+ checks): setup, sign-in, windows, every app, Settings, the Store, updates, Repair, recovery, printing, monitors |
| `test_security.py` | Sandbox escapes, accounts, security boxes, power, `../` paths, download privacy |
| `test_pack.py` | Packed system files read normally in Editor/Shell, copies come out plain, protected folders |
| `test_storepack.py` | The Store packs Phoenix Software's own apps (and nobody else's) |
| `test_installer.py` | Pastebin-style installers and Open Shell here |
| `test_extend.py` | Monitors extended on both sides |
| `test_share.py` | File Share over wireless (`SHARE_WIRED=1` for cable) |
| `test_network.py` | Devices on a cable network |
| `test_files_live.py` | Files refreshing as things change |
| `test_rollback.py <commit>` | Rolling back to a version from before packing, and forward again. Give it a commit from before packing: `b6b2863` |

Every test installs Phoenix the way the real installer does (slimmed and packed);
`PHOENIX_PACK=0` installs plain files instead.

## Differences from the real thing

- Plain Lua 5.2 rather than CC's Cobalt, so a few edge cases differ. In particular a
  program that never yields hangs the emulator, where real CC stops it with "Too long
  without yielding".
- The font in screenshots is DejaVu Sans Mono, not CC's.

Always give it a go in game before a release.
