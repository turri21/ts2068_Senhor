## Objective
- Get the user's Warajevo `.DCK` cartridges to run on the TS2068 MiSTer core (`/home/user/.opencode/agent/ts2068_mister/emu.sv`). LROS/AROS carts should auto-boot; plain-ROM carts need manual paging.
- REMAINING: user must rebuild the core (Quartus, Windows) with the new emu.sv + ts.v and retest. Androids.dck now auto-boots in sim; joystick FIRE fix applied (see below).

## JOYSTICK FIX (ts.v:112-114) — fire button
- Games (e.g. Androids) read the inboard joystick via **AY register 14** (`LD A,01; OUT (F5),0E; IN A,(F6)`). During `IN A,(F6)` the Z80 drives A[15:8]=A=0x01, so `a[8]=1` → the PSG `.io` input = the `joy` wire (real TS2068 A8 joystick decode). Game checks bits 0-3 = up/down/left/right and **bit 7 = fire** (active low).
- BUG: `joy` used `joy1[4]` for fire, but MiSTer `joystick_0[3:0]` = {Up,Down,Left,Right}? NO — MiSTer raw layout is bit0=Right,1=Left,2=Down,3=Up, **4=Start, 5=Select, 6=A(fire), 7=B**. So bit 4 = Start → fire never triggered from A/B/X/Y. FIXED: `joy1[4]`→`joy1[6]`, `joy2[4]`→`joy2[6]` (A button = fire). Direction mapping already correct (joy1[3]→bit0 etc.).
- Port-31 path (`!iorq && !a[5] ? joy1`, ts.v:211) returns raw joy1 — NOT TS2068 layout (bit4 there is Start, and directions inverted). Left as-is: no game under test uses it, and it also serves as the INTACK IM2 vector (changing could disturb interrupt handling).

## Important Details
- **DCK format**: 9-byte header = bank ID (0=DOCK, 254=EXROM, 255=HOME) + 8 chunk descriptors (0=none, 1=RAM, 2=ROM, 3=RAM+img); chunk images concatenated. **LROS** auto-boots always (dock 0x0001=0x01, start at 0x0002/3, chunk spec 0x0004; spec is the low-active F4 mask e.g. 0xFC→F4=0x03). **AROS** (dock 0x8001=0x02) auto-boots if autostart=1.
- **Core memory model (after fix)**: `memM = dataF4`, `memB = dataFF[7]`; F4 bit=1 → alt bank (EXROM if memB, DOCK if !memB). `IN (F4)`/`IN (FF)` return dataF4/dataFF. DivMMC mapper NOT instantiated in emu.sv (not a factor). BLDSCT reads dock 0x0001-0x0004 (LROS) and 0x8000-0x8007 (AROS); cart 0x0000 never read.
- **THE FIX (emu.sv lines ~211-301)**: DCK image is stored linearly at dock[0..] (unchanged). NEW: the first 9 bytes are latched as the header; chunk descriptors → `dckMask` → `dckBase`/`dckTop` (priority encoders, `casez`). Header'd file = size low-nibble == 9 (`ioctl_sz[3:0]`, re-added). Read path: `dckAdj = dckHead ? 16'd9 - {dckBase,13'd0} : 16'd0`; `dockA = docked ? memA + dckAdj : memA`. Gate: `memA[15:13] >= dckBase && <= dckTop && docked`. Old `dckShift`/`dckS`/`was_dck` shift logic removed. For chunk-0 header'd carts adj=+9 (identical to old behavior); raw carts adj=0 (identical to old raw); non-zero chunk carts now map correctly (e.g. Androids chunk 4 → adj=0x8009).
- **Verified via z80-lib sim**: test_lros.dck (head, base0/top1, adj9) → LROS 0x0005; test_lros_raw.dck (raw, base0/top1, adj0) → LROS 0x0005; Androids.dck (head, base4/top4, adj0x8009) → AROS 0x800C, F4=0x10. All auto-boot. yosys `read_verilog emu.sv` = "Successfully finished Verilog frontend" (2 pre-existing tri-state warnings only).
- **Androids.dck** (8201B, 0x2009): header `00 00 00 00 00 02 00 00 00` = bank 0, chunk 4 = ROM (8KB). Image[0x0000..7] = `02 02 0c 80 ef 01 00 00` = **AROS machine-code cart**: lang=2, type=0x02 (AROS), start=**0x800C**, chunkSpec=0xEF (F4=0x10), **autostart=1** → auto-boots in the fixed core. Loader at 0x800C: `DI; LD SP,7FD0; LD HL,802A; LD DE,5DC0; LD BC,1F2C; LDIR; LD HL,9F65; LD DE,5B7D; LD BC,0083; LDIR; JP 7552`. First 11 bytes (0x8000-0x800A) are junk, entry is 0x800C. The earlier analyzer "plain ROM, OUT 244,3" verdict was WRONG (it indexed img[0x8001] past an 8KB image).
- **analyze_dck.py FIXED**: now checks signatures at each present chunk's base (LROS at chunk-0 offset 0x0001, AROS at chunk-4 offset 0x0001), handles raw files (descriptors must be ≤3 AND size must match, else treat whole file as raw chunk-0 image). Correctly reports Androids as AROS autostart=1 auto-boot.
- **Interrupts**: home ROM sets IM2 at 0x0D98 (`ED 56`); INTACK d-bus = joy1 → vector 0x00 → table at 0x0000. Not fully resolved whether this affects carts; sim suppresses interrupts via `on_handle_active_int = lambda: None`.
- **Sim quirks (z80 lib)**: `run()` returns ~every 25000 reads; `on_handle_active_int` no-op + `inn()` returning dataF4/dataFF are REQUIRED or boot corrupts; breakpoints change run() sampling. DON'T breakpoint 0x0005/0x800C blindly — 0x0005 is on the reset path; gate detection on `booted` (hit 0x6815 first) AND F4 mask.
- **Load-order hang** (raw after header'd): likely resolved by the deterministic per-load dckHead/dckBase/dckTop latching; new load re-latches base/top at download end. Dock RAM is still NOT cleared between loads (stale bytes beyond a shorter new file's image are unreachable via the base/top gate).
- **Environment**: no iverilog/verilator, but **yosys** (snap) and ghdl exist for syntax checks; z80 Python lib for simulation; user builds manually with Quartus on Windows — rebuilds cost effort.

## Work State
### Completed
- emu.sv DCK chunk-mapping fix implemented (header latching, base/top priority encoders, read-offset `dckAdj`, size-nibble header detection) and syntax-checked with yosys.
- analyze_dck.py fixed (per-chunk signature check + raw-file detection); all 3 test files classify correctly.
- Sim verification of ALL cases with the exact new read logic: test_lros.dck, test_lros_raw.dck, Androids.dck all auto-boot (LROS 0x0005 / LROS 0x0005 / AROS 0x800C).
- User hardware results (old build): gyruss.dck works, chess.dck works, test_lros.dck white screen, test_lros_raw works on fresh boot, Androids did NOT boot (explained: chunk-4 image unread in old core).

### Active
- User needs to rebuild the core with the new emu.sv AND new ts.v (Quartus) and retest: Androids.dck should AUTO-BOOT, and joystick FIRE should now work (A button → bit 7 of AY R14). Re-verify gyruss/chess/test_lros/test_lros_raw still work, plus raw-after-header'd load order.

### Blocked
- Cannot synthesize/test on hardware from here; rely on user rebuild + retest.
- Multi-bank DCK files not handled (only first bank's header parsed; rare).

## Next Move
1. Tell the user: rebuild the core (new emu.sv + ts.v). Androids.dck auto-boots, and joystick fire (A button) now maps to the game's fire bit. If fire still doesn't respond, check that the gamepad's fire button is mapped to the A button (not B/X/Y/Start) in the MiSTer core's OSD joystick mapping.

## Relevant Files
- `/home/user/.opencode/agent/ts2068_mister/emu.sv` — core; DCK/dock logic lines ~211-301 (docked/dckHead/was_dck/dckBaseComb/dckTopComb/dckBase/dckTop/dckAdj/dockA/memB0); ioctl_sz re-added at ~171.
- `/home/user/.opencode/agent/ts2068_mister/sys/hps_io.sv` — ioctl download/index/addr/wr timing (lines ~625-700; FIO_FILE_TX base addr from host, +1/byte).
- `/home/user/.opencode/agent/ts2068/core/ts.v` — `memM=dataF4`, `memB=dataFF[7]`, `IN (F4)/IN (FF)` return dataF4/dataFF (lines 64-82, 193, 210-218).
- `/home/user/.opencode/agent/ts2068/rom/tc2068-0.rom` etc. — ROMs; home `0x0D98: ED 56` (IM2).
- `/tmp/opencode/ts2068_home.txt`, `/tmp/opencode/ts2068_exrom.txt` — disassemblies (EXTINIT ~1766, BLDSCT 1938, GOTO_BANK 3536).
- `/tmp/opencode/sim/` — sim_boot.py, sim_boot2.py, sim_one.py (older, superseded) + ad-hoc verification scripts (linear-storage/read-offset model, breakpoint-gated detection).
- `/home/user/Downloads/ts2068_tools/` — `test_lros.dck` (0x4009), `test_lros_raw.dck` (0x4000), `Androids.dck` (8201B), `make_test_dck.py`, `analyze_dck.py` (FIXED).
- `z80` Python module (`/home/user/.local/lib/python3.10/site-packages/z80/`) — Z80 emulator for simulation.