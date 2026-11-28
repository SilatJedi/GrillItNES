;=============================================================================
; GrillIt (NES) - main.asm
; Port of the Arduboy game GrillIt. (c) 2026 Madson Noir.
;=============================================================================
;
; A QUICK 6502 PRIMER (read this first)
; -------------------------------------
; The NES CPU is a 6502. It has three 8-bit registers you work with:
;
;   A  - the "accumulator". Almost all math and logic happens here.
;   X  - index register. Used as a loop counter or array index.
;   Y  - index register. Same idea as X.
;
; There are no variables, types, or function arguments in the high-level
; sense. "Variables" are just named memory addresses, and values always
; travel through a register:
;
;       lda grill_x        ; A = memory[grill_x]
;       sta oam+3          ; memory[oam+3] = A        -> oam[3] = grill_x
;
; Subroutines take their inputs in registers (A/X/Y) or in agreed-upon
; zero-page variables, and return results the same way, or in a CPU flag
; (e.g. "carry set = yes"). Each routine's header comment says which.
;
; Instruction cheat sheet (everything used in this file):
;
;   lda / ldx / ldy   load A / X / Y    (lda #5 = the number 5,
;                                        lda foo = the byte AT address foo)
;   sta / stx / sty   store A / X / Y into memory
;   inx/dex iny/dey   X or Y +1 / -1     inc / dec: +1 / -1 a memory byte
;   tax/txa tay/tya   copy between A and X / Y        txs: X -> stack pointer
;   and / ora / eor   bitwise AND / OR / XOR with A
;   asl / lsr         shift A left / right one bit (the bit shifted out -> carry)
;   rol               rotate left through the carry flag
;   clc + adc         add (always clear carry first; carry = overflow out)
;   sec + sbc         subtract (always set carry first; carry CLEAR = borrowed)
;   cmp / cpx / cpy   compare: sets flags as if subtracting, changes nothing.
;                     Afterwards: beq = equal, bcc = less than, bcs = >=
;   bit               test a memory byte's top bits (used to read PPUSTATUS)
;   beq / bne         branch if the last result was zero / not zero
;   bpl / bmi         branch if bit 7 of the last result was 0 / 1
;   bcc / bcs         branch if carry clear / set
;   jmp               goto         jsr / rts   call / return from a subroutine
;   pha / pla         push A onto / pull A off the stack
;   rti               return from an interrupt (NMI or IRQ)
;   sei / cli         disable / enable IRQ interrupts       cld: decimal mode off
;
; Notation: $xx = hex, %xxxxxxxx = binary, plain = decimal. "#" = this literal
; number; no "#" = the byte stored at this address. `<x` / `>x` = low / high
; byte of a 16-bit value. `foo, x` = the byte at foo + X (array indexing).
; `(ptr), y` = the byte at (16-bit address stored in ptr) + Y (a pointer).
;
; Labels: `name:` marks an address. `@name:` is local (only visible until
; the next normal label). A bare `:` is anonymous: `bne :+` jumps to the
; next `:` below, `bne :-` to the previous one above, `:++` two ahead.
;
; Fixed-point math: several speeds are "8.8 fixed point": a whole-pixel byte
; plus a fraction byte (1/256ths). Adding the fraction first and letting its
; carry spill into the whole byte gives smooth sub-pixel movement.
;
; HOW THE NES DRAWS (the short version)
; -------------------------------------
; A separate chip, the PPU, draws the picture. The CPU never draws pixels;
; it fills in tables that the PPU reads on its own:
;
;   * Pattern tables (CHR): the 8x8 pixel tiles, 2 bits per pixel (4 colors).
;     Ours are in CHR-ROM (chr/tiles.chr): background tiles at PPU $0000,
;     sprite tiles at $1000.
;   * Nametables: a 32x30 grid of tile numbers = the background map. We use
;     two side by side (a 512 px wide world).
;   * Attribute tables: which of 4 palettes each 16x16 background area uses.
;   * Palettes: 4 background + 4 sprite palettes of 4 colors each.
;   * OAM: 64 sprites x 4 bytes (Y, tile, attributes, X).
;
; The PPU draws top to bottom, a scanline at a time, 60 times a second.
; After the last line comes a short pause, VBLANK, the only safe time to write
; PPU memory. The PPU announces it by firing an NMI (an interrupt that runs
; `nmi:` below). So every NES game is shaped like this:
;   - main loop: run game logic once per frame, prepare data in RAM
;   - NMI:       during vblank, quickly copy that data to the PPU
;
; THIS GAME
; ---------
;   Title menu: START -> PLAY, OPTIONS -> options screens (src/menus.asm).
;   Sound: src/sound.asm.
;   States (game_state): TITLE -> (START) -> PLAY -> (fuel 0) -> OVER -> (4 s)
;   -> INITIALS (only if the score made the top 10) -> BOARD (top 10, 6 s or
;   Start) -> TITLE. The top 10 is saved in battery RAM (see LEADERBOARD). Title and game over are static screens loaded into nametable 0;
;   switching screens turns rendering off for a frame while the new map is
;   copied in (see SCREEN CHANGES).
;
;   Mapper: MMC3. A chip on the cartridge with a scanline counter that fires
;   an IRQ partway down the screen. During play we use it to change the
;   horizontal scroll per band, which gives the parallax effect:
;
;        y   0- 31  HUD        fixed, sprites hidden (food spawns under it)
;        y  32- 79  sky        scroll_band+0, moves 1 px / 64 frames (moon)
;        y  80-112  mountains  scroll_band+1, 1 px / 16 frames
;        y 113-143  river      scroll_band+2, 1 px / 8 frames
;        y 144-239  ground     scroll_band+3, 1 px / 4 frames (trees)
;
;   Sprites: 8x16 mode (each sprite = 2 stacked tiles). OAM slots:
;        0-5   gas can / explosion (first, so explosions are on top of all)
;        6     unused
;        63    moon reflection (last = under every other sprite)
;        7-15  food (2), rock (2, always behind trees), pellet bag (2, always
;              behind trees), grill (3). build_oam writes these to slots 7-8,
;              11-14 and 60-62; flicker_sprites then packs them into 7-15 and
;              rotates their order on frames with more than 8 sprites on a
;              line (sprite flicker).
;   Explosions always draw in front. Grill, food and gas can draw behind the background (trees)
;   once they're in the ground band (y >= GROUND_BAND_Y), in front above it.
;   Lower slots draw on top. Objects with "behind background" priority come
;   after the in-front ones because of an NES quirk (see build_oam).
;
;   Gameplay is ported from the Arduboy GrillIt.ino: food (drawFood), grill
;   boost/fly (drawGrill, with A and B swapped), rock / pellet bag / gas can
;   (drawRock, drawPelletBag, drawGasCan) and their score gates, HUD meter
;   (drawHUD, turned horizontal), title and game over. Timings are converted
;   from the Arduboy's 30 fps / 128x64 screen to 60 fps / 256x240.
;
; Files: src/sprites.inc (sprite tile numbers), chr/tiles.chr (all tiles,
; hand-edited), chr/bg.nam (game world, 2 nametables), chr/title.nam and
; chr/gameover.nam (1 nametable each). See README.md for the full map.
;=============================================================================

; sprites.inc defines SPR_GRILL, SPR_MEAT_FISH, ... = the OAM tile byte where
; each sprite image starts. .include pastes the file here, like #include.
; (Paths in .include/.incbin are relative to THIS file's folder, src/.)
.include "sprites.inc"

; =============================================================================
; CONSTANTS
; `NAME = value` is an assembler constant: no memory, just a name for a number.
; =============================================================================

; ---- PPU registers -----------------------------------------------------------
; The CPU talks to the PPU through these addresses. A write isn't storing
; data in RAM; it's sending a command to the other chip.
PPUCTRL   = $2000   ; NMI on/off, sprite size, tile tables, nametable (scroll bit 8)
PPUMASK   = $2001   ; rendering on/off for background and sprites
PPUSTATUS = $2002   ; read: bit 7 = in vblank. Reading also resets the
                    ; "first/second write" toggle of PPUSCROLL and PPUADDR
OAMADDR   = $2003   ; where the next sprite write goes
PPUSCROLL = $2005   ; write twice: X scroll, then Y scroll
PPUADDR   = $2006   ; write twice: high, then low byte of a PPU address
PPUDATA   = $2007   ; read/write the byte at PPUADDR; the address then +1
OAMDMA    = $4014   ; write $02 -> hardware copies $0200-$02FF to sprite memory
JOY1      = $4016   ; controller 1

; ---- MMC3 registers ----------------------------------------------------------
; The cartridge's ROM sits at $8000-$FFFF, so writes there do nothing to ROM;
; the MMC3 chip catches them as commands, chosen by the address range.
MMC3_BANK_SEL = $8000       ; "the next $8001 write sets bank register N"
MMC3_BANK_DAT = $8001       ; the bank number for that register
MMC3_MIRROR   = $A000       ; 0 = vertical (2 nametables side by side)
MMC3_PRG_RAM  = $A001       ; bit 7 = enable the 8 KB battery RAM at $6000,
                            ; bit 6 = write-protect it
MMC3_IRQ_LAT  = $C000       ; scanline countdown value
MMC3_IRQ_RLD  = $C001       ; reload the counter from the latch next scanline
MMC3_IRQ_OFF  = $E000       ; disable the IRQ AND acknowledge a pending one
MMC3_IRQ_ON   = $E001       ; enable the IRQ

; ---- PPU settings (each bit is a switch) ----------------------------------------
; PPUCTRL: bit 7 NMI at vblank, bit 5 8x16 sprites, bit 4 BG tiles at $0000 (0),
;          bits 0-1 starting nametable (we OR in the scroll's 9th bit)
; PPUMASK: bit 4 sprites, bit 3 background, bit 2 sprites in left 8 px,
;          bit 1 background in left 8 px
CTRL_VALUE = %10100000      ; NMI on, 8x16 sprites, BG at $0000
MASK_VALUE = %00011010      ; show BG (incl. left 8 px) + sprites, but HIDE
                            ; sprites in the left 8 px so objects leaving the
                            ; left edge slide out instead of popping off
MASK_HUD   = %00001010      ; HUD band: background only. Sprites are hidden
                            ; up here so falling food slides out from under it.

; Bands, top to bottom: HUD (y 0-31, never scrolls), sky + moon, mountains,
; river, ground. The NMI arms the first split; split_gaps has the rest.
; If a split lands one line off in Mesen, nudge these by 1.
FIRST_SPLIT = 31            ; HUD -> sky at y=32

; ---- HUD ---------------------------------------------------------------------
; Tile numbers of the HUD placeholders (added by tools/hud_tiles.py)
; Font: A-Z, then 0-9, then (c), one block in that order.
LETTER_BASE = $64           ; 'A'..'Z' = LETTER_BASE + 0..25
DIGIT_BASE  = $7E           ; '0'..'9' = DIGIT_BASE + 0..9
COPYRIGHT_TILE = $88        ; (c)
METER_BASE  = $89           ; 17 meter pieces: METER_BASE + 2*bottom + (top-bottom),
                            ; then the left and right caps ($9A, $9B)
; Nametable 0 addresses of the values the NMI rewrites each frame
HUD_SCORE_ADDR = $2000 + 1*32 + 8    ; row 1, after "SCORE "
HUD_HIGH_ADDR  = $2000 + 1*32 + 26   ; row 1, after "HIGH "
HUD_METER_ADDR = $2000 + 3*32 + 11   ; row 3, 16 tiles between the caps
HUD_PAUSE_ADDR = $2000 + 2*32 + 13   ; row 2, centered: "PAUSE" while paused

; ---- Controller bits ---------------------------------------------------------
; After read_pad, each bit of `pad` is a button (1 = held):
;   bit 7 A, 6 B, 5 Select, 4 Start, 3 Up, 2 Down, 1 Left, 0 Right
PAD_RIGHT = %00000001
PAD_LEFT  = %00000010
PAD_B     = %01000000       ; boost: move twice as fast
PAD_A     = %10000000       ; fly
PAD_START = %00010000

; ---- Screens -------------------------------------------------------------------
; game_state values. The main loop and the NMI both branch on this.
STATE_TITLE = 0
STATE_PLAY  = 1
STATE_OVER  = 2
STATE_INITIALS = 3          ; entering initials for a new high score
STATE_BOARD = 4             ; top 10 table
MASK_BG_ONLY = %00001010    ; title / game over: background only, no sprites
OVER_TIME   = 240           ; game over shows for 4 s (120 frames at 30 fps)
; where the 3-digit numbers go on the title / game-over nametables
TITLE_HIGH_ADDR = $2000 + 21*32 + 17
OVER_SCORE_ADDR = $2000 + 16*32 + 17
OVER_HIGH_ADDR  = $2000 + 18*32 + 17
; GAME OVER flashes its inner frame (BG palette 3, color 2 = PPU $3F0E)
FLASH_ADDR  = $3F0E
FLASH_ON    = $28           ; must match palette row 3, entry 2
FLASH_OFF   = $0F

; ---- Leaderboard (battery-backed RAM at $6000) --------------------------------
; Layout: 4-byte signature "GRIL", 1 checksum byte, then 10 entries of
; 6 bytes: 3 initials (letter numbers 0-25 = A-Z) + 3 score digits.
; On a new cart / emulator save (or if the data is damaged) the signature or
; checksum won't match and the default table (hs_defaults) is written.
HS_SIG     = $6000
HS_SUM     = $6004
HS_TABLE   = $6010
HS_ENTRY   = 6              ; bytes per entry
HS_BYTES   = 60             ; 10 entries
INIT_SCORE_ADDR   = $2000 + 10*32 + 17  ; initials screen: the score
INIT_LETTERS_ADDR = $2000 + 18*32 + 14  ; initials screen: L _ L _ L
BOARD_FIRST_ROW   = $2000 + 6*32        ; table rows 6, 8, ... 24
BOARD_INIT_COL    = 12
BOARD_SCORE_COL   = 18
BOARD_TIME  = 180           ; table shows 6 s (counted every 2nd frame)
PAD_UP    = %00001000
PAD_DOWN  = %00000100

; ---- Grill movement ----------------------------------------------------------
GRILL_GROUND_Y = 206        ; resting Y (top edge): grill's bottom line sits
                            ; 2 px above the trees' lowest pixel (y 223)
GRILL_MIN_Y    = 32         ; highest it can fly (just below the HUD)
GRILL_MIN_X    = 8          ; left 8 px hide sprites (see MASK_VALUE)
GRILL_MAX_X    = 256 - 24   ; screen width minus grill width
GROUND_BAND_Y  = 144        ; at or below this Y the grill goes behind the
                            ; background (trees); above it, it draws in front
                            ; so the water and mountains don't hide it

; grill_state values (also picks the sprite art)
GRILL_IDLE  = 0
GRILL_BOOST = 1
GRILL_FLY   = 2

; ---- Hazards and pickups -----------------------------------------------------
; Ported from the Arduboy drawRock / drawPelletBag / drawGasCan. Values in
; pellets are half-pellets (x2 the original numbers). Delays are in "ticks"
; of 4 frames so they fit in a byte (1 tick = 1/15 s).
OBJ_GROUND_Y  = GRILL_GROUND_Y  ; 16 px objects sitting on the ground
OBJ_ENTER_X   = 255         ; objects enter from the right edge here

ROCK_SPEED    = 1           ; px per frame, right to left
ROCK_COST     = 32          ; hitting a rock: -16 pellets
ROCK_DELAY    = 63          ; random wait mask: 0-63 ticks (0-4 s) between rocks

BAG_SPEED     = 3           ; px per frame
BAG_GAIN      = 56          ; catching a bag: +28 pellets
BAG_DELAY     = 150         ; ticks between bags (10 s), fixed like the original

GAS_SPEED_LO  = $80         ; fall speed 1.5 px/frame (8.8 fixed point)
GAS_SPEED_HI  = 1
GAS_COST      = 64          ; hit by the can or its explosion: -32 pellets
GAS_DELAY_MIN = 60          ; wait 60-123 ticks (4-8 s) between cans
GAS_DELAY_RND = 63
GAS_BOOM_TIME = 30          ; explosion lasts 30 frames (0.5 s)

; gas_state values
GAS_WAIT  = 0
GAS_FALL  = 1
GAS_BOOM  = 2

; Score gates from the Arduboy drawGame(): each object appears once the
; score is ABOVE its gate.
BAG_GATE  = 10
ROCK_GATE = 20
GAS_GATE  = 30

; sprite palettes for the new objects (change to taste)
ROCK_PAL  = 2
BAG_PAL   = 1
GAS_PAL   = 1           ; food palette 1

; ---- Food ----------------------------------------------------------------------
FOOD_SPAWN_Y = 8            ; starts hidden under the HUD (sprites off above y 32)
; CRT TVs can crop ~8 px off each side, so food only spawns where it's
; fully inside that safe area: X from FOOD_MIN_X to FOOD_MAX_X.
FOOD_SAFE    = 8
FOOD_MIN_X   = FOOD_SAFE
FOOD_MAX_X   = 256 - FOOD_SAFE - 16   ; = 232
FOOD_GROUND_Y = GRILL_GROUND_Y  ; food whose top reaches this has hit the ground
MISS_COST    = 8            ; pellets lost for a missed food (4 pellets, like the
                            ; original), in half-pellet units. 0 = no penalty.

; ---- Pellets (health meter) --------------------------------------------------
; Stored in half-pellet units so the Arduboy's "-0.5 per frame" becomes an
; integer: 255 ~= the original 128 pellets. Boost and fly only work while
; pellets >= PELLET_BURN_MIN (the original's "pellets > 33").
; BURN_COST is spent each frame you boost or fly (1 = the original's 0.5
; pellet). Set it to 0 to make boost and fly free while testing.
PELLET_MAX      = 255
PELLET_BURN_MIN = 67
BURN_COST       = 1

; ---- Moon --------------------------------------------------------------------
; The moon is part of the sky band's background (nametable 0, tile col 24,
; row 6 = world x 192, y 48). It moves by scrolling the sky band.
MOON_WORLD_X = 192
REFLECT_Y   = 120           ; in the river
; OAM attribute byte: bits 0-1 palette, bit 5 behind background, bit 6 flip
; horizontally, bit 7 flip vertically. Behind-background sprites only show
; where the background pixel is color 0, so they pass behind the trees.
OAM_PRI_BEHIND = %00100000

; Our copy of sprite data lives in RAM at $0200-$02FF ("shadow OAM"); the
; game edits it freely and the NMI DMA-copies it to the PPU every frame.
oam = $0200

; =============================================================================
; iNES HEADER - 16 bytes that tell emulators which cartridge hardware to use.
; `.segment` picks the region from mmc3.cfg the following bytes go into.
; `.byte` emits bytes; `.res N, v` emits N copies of v.
; =============================================================================
.segment "HEADER"
    .byte "NES", $1A        ; magic number
    .byte $02               ; 2 x 16 KB PRG-ROM (code + data)
    .byte $01               ; 1 x 8 KB CHR-ROM (tiles)
    .byte $42               ; mapper 4 low nybble (MMC3 controls mirroring),
                            ; bit 1 = battery-backed RAM (saves the leaderboard)
    .byte $00               ; mapper 4 high nybble
    .res 8, $00

; =============================================================================
; VARIABLES
; Zero page ($0000-$00FF) is faster to access, and `(ptr), y` pointers must
; live there, so most variables go here. `.res N` reserves N bytes. All RAM
; is cleared to 0 at power-on by the reset code.
; =============================================================================
.segment "ZEROPAGE"
frame_done:  .res 1         ; NMI sets it; the main loop waits for it
frame_count: .res 1         ; +1 per frame, wraps 255 -> 0; used for timing
pad:         .res 1         ; controller 1, one bit per button (see PAD_*)
irq_index:   .res 1         ; which parallax split comes next this frame (0-3)
scroll_band: .res 4         ; X scroll low byte: sky, mountains, river, ground/trees
scroll_hi:   .res 4         ; bit 0 = which nametable (512 px wrap)
grill_x:     .res 1
grill_x_sub: .res 1         ; fraction of a pixel (1/256ths) for grill_x
grill_y:     .res 1         ; top edge of the grill
grill_speed: .res 1         ; px per frame this frame: 1 normal, 2 boosting
grill_state: .res 1         ; GRILL_IDLE / GRILL_BOOST / GRILL_FLY
pellets:     .res 1         ; fuel / health, in half-pellets (see PELLET_MAX)
score_bin:   .res 1         ; score as a plain number (stops at 255), for difficulty
food_x:      .res 1
food_y:      .res 1         ; whole pixels
food_sub:    .res 1         ; fraction of a pixel (1/256ths) for smooth slow falls
food_kind:   .res 1         ; 0-5: ham, fish, burger, pizza, chicken, steak
seed:        .res 2         ; random number generator state (never both 0)
pad_prev:    .res 1         ; last frame's buttons, to spot new presses
pad_new:     .res 1         ; buttons pressed THIS frame (were up last frame)
game_state:  .res 1         ; STATE_TITLE / STATE_PLAY / STATE_OVER
ppu_off:     .res 1         ; 1 = NMI keeps rendering off (while loading a screen)
state_timer: .res 1         ; frames left on the game-over screen
paused:      .res 1         ; 1 = game paused (Start toggles it during play)
; menu variables (used by src/menus.asm and the NMI). Declared here, before
; any code uses them, so ca65 knows they're zero page; a variable it hasn't
; seen yet gets slower absolute addressing and a warning.
menu_count:   .res 1        ; items in the current menu (0 = no menu/cursor)
menu_sel:     .res 1        ; selected item
menu_top:     .res 2        ; VRAM address of the cursor next to item 0
msg_addr:     .res 2        ; VRAM address of the message line (high 0 = none)
debug_return: .res 1        ; 1 = previewing from DEBUG: come back there
init_letters: .res 3        ; initials being entered, 0-25 = A-Z
init_pos:    .res 1         ; which of the 3 letters is selected
init_tiles:  .res 3         ; tiles for the NMI to draw (selected one blinks)
rock_x:      .res 1
rock_on:     .res 1         ; 0 = waiting off-screen, 1 = on screen
rock_timer:  .res 1         ; ticks until the next rock
bag_x:       .res 1
bag_on:      .res 1
bag_timer:   .res 1
gas_x:       .res 1
gas_y:       .res 1
gas_sub:     .res 1         ; fraction of a pixel
gas_state:   .res 1         ; GAS_WAIT / GAS_FALL / GAS_BOOM
gas_timer:   .res 1         ; ticks while waiting, frames while exploding
obj_x:       .res 1         ; hit_grill inputs: the other object's box
obj_y:       .res 1
obj_w:       .res 1
obj_h:       .res 1
score_digits: .res 3        ; score as decimal digits: hundreds, tens, ones
high_digits:  .res 3        ; high score, same format
m_top:       .res 1         ; build_meter scratch: pixels left on the top line
m_bot:       .res 1         ;   ... and the bottom line
m_b:         .res 1         ;   this tile's bottom-line pixels (0-8)
m_d:         .res 1         ;   this tile's top minus bottom (0 or 1)
flicker_rot: .res 1         ; which sprite group goes first this frame (0-3)
ptr:         .res 2         ; general 16-bit pointer (low, high); also used as
                            ; two scratch bytes by build_oam and put_16x16

; BSS = ordinary RAM ($0300+), for things that don't need zero page speed
.segment "BSS"
hud_meter:   .res 16        ; meter tile numbers, copied to the HUD by the NMI
flick_buf:   .res 36        ; flicker_sprites: food, rock, bag, grill sprites

; =============================================================================
; READ-ONLY DATA (ROM $8000-$DFFF, see mmc3.cfg)
; =============================================================================
.segment "RODATA"

; 32 bytes loaded into the PPU palette at reset. Each row is one palette;
; numbers are NES color codes ($0F black, $30 white, ...). Entry 0 of every
; row should be the same: the PPU shares one backdrop color, and the sprite
; rows' entry 0 is mirrored onto it.
palette:
    ; background
    .byte $0F,$08,$2D,$07   ; 0 sky + mountains (3 = night sky)
    .byte $0F,$01,$11,$30   ; 1 river (blues)
    .byte $0F,$08,$18,$07   ; 2 ground / trees (greens)
    .byte $0F,$38,$28,$30   ; 3 moon (background)
    ; sprites
    .byte $0F,$30,$2D,$27   ; 0 grill
    .byte $0F,$06,$37,$30   ; 1 food: ham, burger, pizza, chicken, steak
    .byte $0F,$21,$11,$30   ; 2 reflection
    .byte $0F,$01,$21,$31   ; 3 food: fish

bg_nametable:
    .incbin "../chr/bg.nam"
title_nametable:            ; 1 KB, nametable 0 only (from tools/screens.py)
    .incbin "../chr/title.nam"
gameover_nametable:
    .incbin "../chr/gameover.nam"
initials_nametable:         ; from tools/leaderboard_screens.py
    .incbin "../chr/initials.nam"
board_nametable:
    .incbin "../chr/board.nam"


hs_signature:
    .byte "GRIL"
; Default top 10 (initials as letter numbers: M=12 N=13 R=17, then digits)
hs_defaults:
    .byte 12,13,17, 0,5,0   ; MNR 050
    .byte 12,13,17, 0,4,5   ; MNR 045
    .byte 12,13,17, 0,4,0
    .byte 12,13,17, 0,3,5
    .byte 12,13,17, 0,3,0
    .byte 12,13,17, 0,2,5
    .byte 12,13,17, 0,2,0
    .byte 12,13,17, 0,1,5
    .byte 12,13,17, 0,1,0
    .byte 12,13,17, 0,0,5   ; MNR 005

; Lines between splits. Each split lands a line or two into the next band's
; blank top rows, so the scroll change never touches visible art.
; Each IRQ fires gap+1 lines after the previous one.
; index 1: sky -> mountains (80), 2: mountains -> river (113),
; 3: river -> ground (144). Index 0 is FIRST_SPLIT, set in the NMI.
split_gaps:
    .byte 0, 47, 32, 30

; Grill horizontal speed, 8.8 fixed point (px, 1/256 px) per frame,
; index 0 = normal, 1 = boost (B).
; Arduboy: 1 px/frame (2 boosting) at 30 fps over a 104 px track
; (128 - 24 grill) = 3.47 s edge to edge (1.73 s boosting).
; NES track: GRILL_MIN_X..GRILL_MAX_X = 224 px at 60 fps, so
; 224 / (3.47 * 60) = 1.077 px/frame -> $0114, boost 2.154 -> $0228.
grill_x_speed_lo:
    .byte $14, $28
grill_x_speed_hi:
    .byte $01, $02

; Food art and palette, indexed by food_kind (same order as the Arduboy meat[])
food_tiles:
    .byte SPR_MEAT_HAM, SPR_MEAT_FISH, SPR_MEAT_BURGER
    .byte SPR_MEAT_PIZZA, SPR_MEAT_CHICKEN, SPR_MEAT_STEAK
food_pal:
    .byte 1, 3, 1, 1, 1, 1

; Fall speed per difficulty level, as 8.8 fixed point (whole px, 1/256 px)
; per frame. Tuned so food takes about as long to fall as on the Arduboy:
; ~6.5 s, 4.5 s, 3 s, 1.5 s. Level goes up at scores 5, 15 and 25.
fall_speed_lo:
    .byte 113, 155, 232, 208
fall_speed_hi:
    .byte 0,   0,   0,   1

; Initial MMC3 bank registers R0-R7, written in order at reset:
;   R0-R1 2 KB CHR at PPU $0000/$0800 (background), R2-R5 1 KB CHR at
;   $1000-$1C00 (sprites), R6-R7 8 KB PRG at CPU $8000/$A000.
; These values map everything straight through (no real switching).
mmc3_banks:
    .byte 0, 2, 4, 5, 6, 7, 0, 1

; flicker_sprites: the sprites checked for crowding (OAM byte offsets as
; build_oam writes them): gas/explosion 0-5, reflection 63, food 7-8,
; rock 11-12, bag 13-14, grill 60-62
ovf_list:
    .byte 0, 4, 8, 12, 16, 20, 252, 28, 32, 44, 48, 52, 56, 240, 244, 248
OVF_COUNT = 16
; the 4 groups that take turns: food, rock, bag, grill (offset in
; flick_buf, length in bytes)
; HUD text written by the NMI each frame: "PAUSE" or 5 blank tiles
pause_text:
    .byte LETTER_BASE+15, LETTER_BASE+0, LETTER_BASE+20, LETTER_BASE+18, LETTER_BASE+4  ; P A U S E
    .byte 0, 0, 0, 0, 0
grp_start:
    .byte 0, 8, 16, 24
grp_len:
    .byte 8, 8, 8, 12

; =============================================================================
; RESET - power-on / reset button. The address is in VECTORS at the bottom.
; Puts the hardware in a known state, loads the palette and the title screen.
; =============================================================================
.segment "CODE"
reset:
    sei
    cld
    ldx #$40
    stx $4017               ; no APU frame IRQ
    ldx #$FF
    txs                     ; stack pointer = $FF (stack is $0100-$01FF)
    inx                     ; X = 0 (wraps)
    stx PPUCTRL             ; NMI off
    stx PPUMASK             ; rendering off
    stx $4010               ; sound DMC IRQ off
    stx MMC3_IRQ_OFF

    ; MMC3 banks: linear CHR and PRG
    ldx #0
@banks:
    stx MMC3_BANK_SEL
    lda mmc3_banks, x
    sta MMC3_BANK_DAT
    inx
    cpx #8
    bne @banks
    lda #0
    sta MMC3_MIRROR         ; vertical mirroring: two nametables, bands wrap every 512 px

    ; The PPU ignores writes for a while after power-on; waiting for two
    ; vblanks is the standard fix. `bit PPUSTATUS` puts bit 7 into the N
    ; flag, and bpl loops while it's 0.
@vblank1:
    bit PPUSTATUS
    bpl @vblank1

    ; Clear all 2 KB of RAM: X = 0..255, one byte of each 256-byte page per
    ; pass; the loop ends when X wraps back to 0. Page $02 (shadow OAM) gets
    ; $FF instead, which puts every sprite at Y 255 = hidden.
    ldx #0
@clear_ram:
    lda #$00
    sta $0000, x
    sta $0100, x
    sta $0300, x
    sta $0400, x
    sta $0500, x
    sta $0600, x
    sta $0700, x
    lda #$FF
    sta oam, x              ; all sprites off-screen
    inx
    bne @clear_ram

@vblank2:
    bit PPUSTATUS
    bpl @vblank2

    ; palette: set PPUADDR to $3F00, then each PPUDATA write stores a byte
    ; and moves to the next address
    lda #$3F
    sta PPUADDR
    lda #$00
    sta PPUADDR
    ldx #0
@pal:
    lda palette, x
    sta PPUDATA
    inx
    cpx #32
    bne @pal

    lda #$E1                ; any non-zero starting seed
    sta seed
    lda #$AC
    sta seed+1
    jsr apu_init            ; sound chip on, all channels silent
    lda #$80                ; enable battery RAM (readable and writable)
    sta MMC3_PRG_RAM
    jsr hs_load             ; check/initialize the leaderboard, set high_digits
    jsr show_title          ; rendering is still off, so load it directly

    ; Turn on NMI at a clean vblank. From here the NMI runs every frame and
    ; turns rendering on.
@vblank3:
    bit PPUSTATUS
    bpl @vblank3
    lda #CTRL_VALUE
    sta PPUCTRL
    cli                     ; allow MMC3 IRQs

; =============================================================================
; MAIN LOOP - one pass per frame. It spins until the NMI sets frame_done,
; which locks the game to 60 fps. Game logic only touches RAM; the NMI does
; the PPU work.
; =============================================================================
main_loop:
    lda frame_done
    beq main_loop
    lda #0
    sta frame_done

    jsr read_pad
    jsr stir_random         ; advance/reseed the RNG every frame (sets pad_new)
    jsr run_state           ; this frame's logic for the current screen
    jsr sound_update        ; advance sound effects and music one frame
    inc frame_count
    jmp main_loop

; -----------------------------------------------------------------------------
; play_frame: one frame of gameplay (STATE_PLAY).
; -----------------------------------------------------------------------------
play_frame:
    lda pad_new             ; Start toggles pause
    and #PAD_START
    beq :+
    lda paused
    eor #1
    sta paused
    jsr music_pause         ; music silent while paused
:   lda paused
    bne @done               ; paused: skip all game logic this frame. Sprites
                            ; and the HUD keep showing the frozen state.
    jsr update_grill
    jsr update_food
    jsr update_hazards
    jsr update_scroll
    jsr build_oam
    jsr flicker_sprites     ; reorder sprites if a scanline has too many
    jsr build_meter
    jsr update_high
    lda pellets             ; out of fuel = game over (like the original)
    bne @done
    jmp game_over
@done:
    rts

; -----------------------------------------------------------------------------
; over_frame: GAME OVER shows 4 s, then initials entry (if the score made the
; top 10) or straight to the table. From DEBUG it goes back to DEBUG.
; -----------------------------------------------------------------------------
over_frame:
    dec state_timer
    bne @done
    lda debug_return
    beq :+
    jmp go_debug
:   jsr hs_qualifies
    bcc :+
    jmp go_initials
:   jmp go_board
@done:
    rts

; =============================================================================
; SCREEN CHANGES
; Writing lots of nametable data needs rendering OFF (writes during rendering
; corrupt the picture). screen_off asks the NMI to turn it off and waits a
; frame; then we can write as much as we like; screen_on lets the next NMI
; turn rendering back on for the new state. The screen is black for a frame
; or two, which is how most NES games switch screens.
; =============================================================================
screen_off:
    lda #0                  ; new screen: no menu cursor / message line yet
    sta menu_count
    sta msg_addr+1
    lda #1
    sta ppu_off
    lda #0
    sta frame_done
:   lda frame_done          ; wait for an NMI to apply it
    beq :-
    rts

screen_on:
    lda #0
    sta ppu_off
    rts

; copy_nametable: copy X pages (256 bytes each) from (ptr) to PPU $2000.
copy_nametable:
    bit PPUSTATUS
    lda #$20
    sta PPUADDR
    lda #$00
    sta PPUADDR
    ldy #0
:   lda (ptr), y
    sta PPUDATA
    iny
    bne :-
    inc ptr+1
    dex
    bne :-
    rts

; write3: write 3 digit tiles at the current PPUADDR.
; X = 0 for the score, 3 for the high score (high_digits follows score_digits).
write3:
    ldy #3
:   lda score_digits, x
    clc
    adc #DIGIT_BASE
    sta PPUDATA
    inx
    dey
    bne :-
    rts

; set_ppu_addr: PPUADDR = A (high byte), Y (low byte)
set_ppu_addr:
    bit PPUSTATUS
    sta PPUADDR
    sty PPUADDR
    rts

go_title:
    jsr screen_off
show_title:                 ; (reset jumps in here with rendering already off)
    lda #<title_nametable
    sta ptr
    lda #>title_nametable
    sta ptr+1
    ldx #4
    jsr copy_nametable
    lda #>TITLE_HIGH_ADDR
    ldy #<TITLE_HIGH_ADDR
    jsr set_ppu_addr
    ldx #3
    jsr write3
    jsr title_menu_setup    ; START / OPTIONS menu, title music
    lda #STATE_TITLE
    sta game_state
    jmp screen_on

start_game:
    jsr screen_off
    lda #<bg_nametable      ; both game nametables (2 KB)
    sta ptr
    lda #>bg_nametable
    sta ptr+1
    ldx #8
    jsr copy_nametable
    jsr new_game
    lda #SONG_GAME
    jsr music_play
    lda #STATE_PLAY
    sta game_state
    jmp screen_on

game_over:
    jsr music_stop
    lda #SFX_GAMEOVER
    jsr sfx_play
    jsr screen_off
    lda #<gameover_nametable
    sta ptr
    lda #>gameover_nametable
    sta ptr+1
    ldx #4
    jsr copy_nametable
    lda #>OVER_SCORE_ADDR
    ldy #<OVER_SCORE_ADDR
    jsr set_ppu_addr
    ldx #0
    jsr write3
    lda #>OVER_HIGH_ADDR
    ldy #<OVER_HIGH_ADDR
    jsr set_ppu_addr
    ldx #3
    jsr write3
    lda #OVER_TIME
    sta state_timer
    lda #STATE_OVER
    sta game_state
    jmp screen_on

; =============================================================================
; LEADERBOARD
; =============================================================================

; hs_checksum: A = sum of the 60 table bytes (wrapping at 256).
hs_checksum:
    lda #0
    ldx #HS_BYTES - 1
    clc
:   adc HS_TABLE, x
    clc
    dex
    bpl :-
    rts

; hs_load: at power-on. If the battery RAM doesn't hold a valid table
; (wrong signature or checksum), write the defaults. Then show the #1
; score as the high score.
hs_load:
    ldx #3
:   lda HS_SIG, x
    cmp hs_signature, x
    bne hs_reset
    dex
    bpl :-
    jsr hs_checksum
    cmp HS_SUM
    beq hs_top_to_high
    ; fall through: bad data -> defaults

; hs_reset: write the default top 10 (also OPTIONS > RESET HIGH SCORES).
hs_reset:
    ldx #HS_BYTES - 1
:   lda hs_defaults, x
    sta HS_TABLE, x
    dex
    bpl :-
    ldx #3
:   lda hs_signature, x
    sta HS_SIG, x
    dex
    bpl :-
    jsr hs_checksum
    sta HS_SUM
    ; fall through
hs_top_to_high:             ; high_digits = the #1 entry's score
    ldx #2
:   lda HS_TABLE+3, x
    sta high_digits, x
    dex
    bpl :-
    rts

; score_beats_entry: carry SET if the current score is higher than the
; entry at table offset X (0, 6, ... 54). Digit-by-digit like update_high.
; X is preserved.
score_beats_entry:
    stx obj_x
    ldy #0
:   lda score_digits, y
    cmp HS_TABLE+3, x
    bcc @no                 ; lower digit -> lower score
    bne @yes                ; higher digit -> higher score
    inx
    iny
    cpy #3
    bne :-
@no:                        ; (equal scores don't push an entry off)
    ldx obj_x
    clc
    rts
@yes:
    ldx obj_x
    sec
    rts

; hs_qualifies: carry SET if the score makes the top 10 (beats #10).
hs_qualifies:
    ldx #HS_BYTES - HS_ENTRY
    jmp score_beats_entry

; hs_insert: put init_letters + score into the table at the right rank,
; pushing lower entries down one (the old #10 falls off), then update the
; checksum and the high score.
hs_insert:
    ldx #0                  ; find the first entry we beat
:   jsr score_beats_entry
    bcs @found
    txa
    clc
    adc #HS_ENTRY
    tax
    cpx #HS_BYTES
    bne :-
    rts                     ; (didn't qualify after all)
@found:
    stx obj_y               ; obj_y = insert offset
    ldy #HS_BYTES - HS_ENTRY - 1   ; last byte of entry #9
    cpy obj_y
    bcc @write              ; inserting at #10: nothing to move
@shift:                     ; move bytes [insert .. entry 9] down 6 bytes
    lda HS_TABLE, y
    sta HS_TABLE + HS_ENTRY, y
    cpy obj_y
    beq @write
    dey
    jmp @shift
@write:
    ldx obj_y
    ldy #0
:   lda init_letters, y
    sta HS_TABLE, x
    lda score_digits, y
    sta HS_TABLE+3, x
    inx
    iny
    cpy #3
    bne :-
    jsr hs_checksum
    sta HS_SUM
    jmp hs_top_to_high

; ---- initials entry screen -------------------------------------------------
go_initials:
    jsr screen_off
    lda #<initials_nametable
    sta ptr
    lda #>initials_nametable
    sta ptr+1
    ldx #4
    jsr copy_nametable
    lda #>INIT_SCORE_ADDR
    ldy #<INIT_SCORE_ADDR
    jsr set_ppu_addr
    ldx #0
    jsr write3
    lda #0                  ; start at "AAA", first letter selected
    sta init_letters
    sta init_letters+1
    sta init_letters+2
    sta init_pos
    jsr initials_tiles
    lda #STATE_INITIALS
    sta game_state
    jmp screen_on

; update_initials: Up/Down change the selected letter (wrapping A<->Z),
; A or Right = next letter, B or Left = back, Start (or A on the last
; letter) = done -> save and show the table.
update_initials:
    ldx init_pos
    lda pad_new
    and #PAD_UP
    beq :+
    inc init_letters, x
    lda init_letters, x
    cmp #26
    bcc :+
    lda #0                  ; Z -> A
    sta init_letters, x
:   lda pad_new
    and #PAD_DOWN
    beq :+
    dec init_letters, x
    bpl :+
    lda #25                 ; A -> Z
    sta init_letters, x
:   lda pad_new
    and #PAD_B | PAD_LEFT
    beq :+
    lda init_pos
    beq :+
    dec init_pos
:   lda pad_new
    and #PAD_START
    bne @done
    lda pad_new
    and #PAD_A | PAD_RIGHT
    beq @show
    lda init_pos
    cmp #2
    bcc :+
    lda pad_new             ; Right on the last letter does nothing,
    and #PAD_A              ; A finishes
    bne @done
    beq @show
:   inc init_pos
@show:
    jmp initials_tiles
@done:
    lda debug_return        ; previewing from DEBUG: don't save, go back
    beq :+
    jmp go_debug
:   jsr hs_insert
    jmp go_board

; initials_tiles: init_letters -> init_tiles for the NMI; the selected
; letter blinks (blank for 8 frames out of 16).
initials_tiles:
    lda frame_count
    and #8
    sta obj_w               ; non-zero = blink "off" phase
    ldx #2
@letter:
    lda init_letters, x
    clc
    adc #LETTER_BASE        ; letter number -> tile
    cpx init_pos
    bne @store              ; not the selected letter
    ldy obj_w
    beq @store              ; "on" phase
    lda #0                  ; "off" phase: blank tile
@store:
    sta init_tiles, x
    dex
    bpl @letter
    rts

; ---- top 10 table screen ---------------------------------------------------
; go_board: load the table screen and write all 10 entries from battery RAM.
go_board:
    jsr screen_off
    lda #<board_nametable
    sta ptr
    lda #>board_nametable
    sta ptr+1
    ldx #4
    jsr copy_nametable
    lda #<BOARD_FIRST_ROW   ; ptr = start of the current row in VRAM
    sta ptr
    lda #>BOARD_FIRST_ROW
    sta ptr+1
    ldx #0                  ; X = entry offset in HS_TABLE
@entry:
    lda ptr
    clc
    adc #BOARD_INIT_COL
    tay
    lda ptr+1
    jsr set_ppu_addr
    lda #3
    sta obj_h
:   lda HS_TABLE, x         ; initials: letter number -> tile
    clc
    adc #LETTER_BASE
    sta PPUDATA
    inx
    dec obj_h
    bne :-
    lda ptr
    clc
    adc #BOARD_SCORE_COL
    tay
    lda ptr+1
    jsr set_ppu_addr
    lda #3
    sta obj_h
:   lda HS_TABLE, x         ; score digits -> digit tiles
    clc
    adc #DIGIT_BASE
    sta PPUDATA
    inx
    dec obj_h
    bne :-
    lda ptr                 ; next row: +2 rows = +64 bytes
    clc
    adc #64
    sta ptr
    lda ptr+1
    adc #0
    sta ptr+1
    cpx #HS_BYTES
    bne @entry
    lda #BOARD_TIME
    sta state_timer
    lda #STATE_BOARD
    sta game_state
    jmp screen_on

; update_board: back to the title after 6 s, or on Start.
update_board:
    lda pad_new
    and #PAD_START
    bne @title
    lda frame_count
    and #1
    bne @stay
    dec state_timer
    beq @title
@stay:
    rts
@title:
    lda debug_return        ; previewing from DEBUG: go back there
    beq :+
    jmp go_debug
:   jmp go_title

; new_game: reset everything for a fresh run (Arduboy setupGameVars).
; The high score and the RNG seed are kept.
new_game:
    lda #116
    sta grill_x
    lda #GRILL_GROUND_Y
    sta grill_y
    lda #0
    sta grill_x_sub
    sta grill_state
    sta score_bin
    sta score_digits
    sta score_digits+1
    sta score_digits+2
    sta bag_on
    sta paused
    lda #PELLET_MAX
    sta pellets
    lda #BAG_DELAY
    sta bag_timer
    jsr spawn_food
    jsr reset_rock
    jsr reset_gas
    jsr build_meter         ; so the HUD is right on the first frame
    rts

; -----------------------------------------------------------------------------
; read_pad: controller 1 -> `pad`.
; The controller is a shift register: write 1 then 0 to JOY1 to latch the
; buttons, then each read returns one button in bit 0 (A, B, Select, Start,
; Up, Down, Left, Right). Trick: `pad` starts as 1; each pass shifts a button
; in from the right, and after 8 passes that 1 falls out into carry, which
; ends the loop - no counter needed.
; -----------------------------------------------------------------------------
read_pad:
    lda #1
    sta JOY1
    sta pad                 ; ring counter: loop ends when this 1 shifts out
    lsr a
    sta JOY1
@loop:
    lda JOY1
    lsr a
    rol pad
    bcc @loop
    rts

; -----------------------------------------------------------------------------
; update_grill: boost (B), fly (A), gravity, left/right. Port of the
; Arduboy drawGrill(), with the buttons swapped (A flies, B boosts).
;
;   B held + enough fuel -> speed 2 and burn fuel
;   A held + enough fuel -> rise by `speed` px and burn fuel
;                           (only one burn per frame when doing both)
;   otherwise            -> fall by `speed` px until back on the ground
;   Left/Right           -> move by `speed` px, clamped to the screen
; -----------------------------------------------------------------------------
update_grill:
    lda #1
    sta grill_speed
    lda #GRILL_IDLE
    sta grill_state

    ; ---- boost ---------------------------------------------------------------
    lda pad
    and #PAD_B
    beq @fly                ; B not held
    jsr can_burn
    bcc @fly                ; carry clear = not enough fuel
    jsr burn_pellets
    lda #2
    sta grill_speed
    lda #GRILL_BOOST
    sta grill_state

    ; ---- fly -----------------------------------------------------------------
@fly:
    lda pad
    and #PAD_A
    beq @fall               ; A not held
    jsr can_burn
    bcc @fall
    lda grill_state
    bne :+                  ; already paid for this frame by boosting
    jsr burn_pellets
:   lda #GRILL_FLY
    sta grill_state
    lda grill_y
    sec
    sbc grill_speed         ; rise
    cmp #GRILL_MIN_Y
    bcs :+                  ; still at or below the ceiling -> keep it
    lda #GRILL_MIN_Y        ; clamp at the ceiling
:   sta grill_y
    jmp @horizontal

    ; ---- gravity -------------------------------------------------------------
@fall:
    lda grill_y
    clc
    adc grill_speed         ; fall
    cmp #GRILL_GROUND_Y
    bcc :+                  ; still above the ground -> keep it
    lda #GRILL_GROUND_Y     ; landed
:   sta grill_y

    ; ---- left / right --------------------------------------------------------
; X speed is fractional (8.8 fixed point: grill_x.grill_x_sub) so crossing
; the screen takes the same time as on the Arduboy - see grill_x_speed_lo.
@horizontal:
    ldy grill_speed
    dey                     ; Y = 0 normal, 1 boost (table index)
    lda pad
    and #PAD_LEFT
    beq @right
    lda grill_x_sub         ; 16-bit subtract, low byte first
    sec
    sbc grill_x_speed_lo, y
    sta grill_x_sub
    lda grill_x
    sbc grill_x_speed_hi, y
    bcc @clamp_left         ; went below 0
    cmp #GRILL_MIN_X
    bcs :+                  ; still at or right of the limit -> keep it
@clamp_left:
    lda #0
    sta grill_x_sub
    lda #GRILL_MIN_X
:   sta grill_x
    rts                     ; Left wins if both are held (like the original)
@right:
    lda pad
    and #PAD_RIGHT
    beq @done
    lda grill_x_sub         ; 16-bit add
    clc
    adc grill_x_speed_lo, y
    sta grill_x_sub
    lda grill_x
    adc grill_x_speed_hi, y
    bcs @clamp_right        ; went past 255
    cmp #GRILL_MAX_X
    bcc :+
@clamp_right:
    lda #0
    sta grill_x_sub
    lda #GRILL_MAX_X
:   sta grill_x
@done:
    rts

; -----------------------------------------------------------------------------
; can_burn: carry set if there's enough fuel to boost or fly.
; (cmp sets carry when A >= the value, so the result falls straight out.)
; -----------------------------------------------------------------------------
can_burn:
    lda pellets
    cmp #PELLET_BURN_MIN
    rts

; -----------------------------------------------------------------------------
; burn_pellets: spend BURN_COST fuel, never going below 0.
; -----------------------------------------------------------------------------
burn_pellets:
    lda pellets
    sec
    sbc #BURN_COST
    bcs :+                  ; no borrow -> result is valid
    lda #0
:   sta pellets
    rts

; -----------------------------------------------------------------------------
; update_scroll: advance the parallax bands. Speeds match the Arduboy version
; at 60 fps: mountains every 16 frames, river every 8, trees every 4, sky
; (moon) every 64. `frame_count AND 15` is 0 once every 16 frames - a cheap
; "every N frames" test when N is a power of 2.
; -----------------------------------------------------------------------------
update_scroll:
    lda frame_count
    and #15
    bne :+
    ldx #1
    jsr scroll_step
:   lda frame_count
    and #7
    bne :+
    ldx #2
    jsr scroll_step
:   lda frame_count
    and #3
    bne :+
    ldx #3
    jsr scroll_step
:   lda frame_count
    and #63
    bne :+
    ldx #0                  ; band 0 = sky, which carries the moon
    jsr scroll_step
:   rts

; scroll_step: band X += 1 px. The scroll is 9 bits: scroll_band (low 8) +
; scroll_hi (bit 8 = which nametable). When the low byte wraps 255 -> 0 the
; high bit flips. Bigger scroll = picture moves left.
scroll_step:
    inc scroll_band, x
    bne :+
    lda scroll_hi, x
    eor #1
    sta scroll_hi, x
:   rts

; -----------------------------------------------------------------------------
; build_oam: write this frame's sprites into shadow OAM ($0200).
; Each sprite is 4 bytes: +0 Y (minus 1: the PPU draws one line lower),
; +1 tile (8x16 mode: bit 0 picks the $1000 table, already in the SPR_
; constants; the next 8 px column of an image is tile + 2), +2 attributes,
; +3 X. Sprite N starts at oam + N*4. Y = $FF hides a sprite.
;
; Slot order matters: lower slots draw on top. The behind-background objects
; (rock, bag, grill) come AFTER the in-front ones because of an NES quirk:
; a behind-background sprite in an earlier slot would cut holes in later,
; normal sprites that overlap it. Full slot map at the top of this file.
; -----------------------------------------------------------------------------
build_oam:
    ; reflection: 1 sprite in the LAST slot (63), under the background moon.
    ; Last = lowest priority, so it never draws over another sprite.
    ; Moon's screen X = MOON_WORLD_X - sky scroll, as a 9-bit number (0-511).
    ; Reflection X = that + 4 (centered under the 16 px moon).
    ; If the result is 256 or more, the moon is off-screen: hide the sprite.
    lda #<(MOON_WORLD_X + 4)
    sec
    sbc scroll_band+0       ; low byte of (moon + 4 - scroll)
    sta ptr                 ; borrow ptr as scratch
    lda #>(MOON_WORLD_X + 4)
    sbc scroll_hi+0         ; high byte (subtract with the borrow)
    and #1                  ; keep the 9th bit: wraps at 512 like the world
    beq @reflect_on
    lda #$FF                ; off-screen: Y = $FF hides the sprite
    sta oam+252
    bne @reflect_done       ; always taken (A is $FF, not zero)
@reflect_on:
    lda #REFLECT_Y
    sta oam+252
    lda #SPR_MOON_REFLECT
    sta oam+253
    lda #2
    sta oam+254
    lda ptr
    sta oam+255
@reflect_done:

    ; food: 2 sprites (16x16) in slots 7-8, before the grill so a food item
    ; passing over the grill draws on top of it
    lda food_y
    sec
    sbc #1                  ; OAM Y is one line early
    sta oam+28
    sta oam+32
    ldx food_kind
    lda food_tiles, x
    sta oam+29              ; left column
    clc
    adc #2
    sta oam+33              ; right column
    lda food_y              ; behind the trees once it's down in the ground
    cmp #GROUND_BAND_Y      ; band, in front above it (same rule as the grill)
    lda food_pal, x         ; (lda doesn't change carry from the cmp)
    bcc :+
    ora #OAM_PRI_BEHIND
:   sta oam+30
    sta oam+34
    lda food_x
    sta oam+31
    clc
    adc #8
    sta oam+35

    ; ---- gas can / explosion: slots 0-5 (oam+0..+23) ------------------------
    ; First in OAM so the explosion draws on top of every other sprite.
    ldx #0
:   lda #$FF                ; start with all 6 hidden
    sta oam, x
    inx
    inx
    inx
    inx
    cpx #24
    bne :-
    ; attribute: palette, plus behind-background once in the ground band
    lda #GAS_PAL
    ldy gas_y
    cpy #GROUND_BAND_Y
    bcc :+
    ora #OAM_PRI_BEHIND
:   sta obj_w               ; borrow obj_w to hold the attribute
    lda gas_state
    cmp #GAS_FALL
    bne @not_falling
    lda gas_y
    sta ptr                 ; ptr   = Y
    lda gas_x
    sta ptr+1               ; ptr+1 = X
    lda #SPR_GASCAN
    ldx #0
    ldy obj_w
    jsr put_16x16
    jmp @gas_done
@not_falling:
    cmp #GAS_BOOM
    bne @gas_done
    ; explosion: 24x32 art (3 columns x 2 rows of 8x16), drawn 4 px left
    ; and 8 px up from the can, alternating two frames every 2 frames
    lda frame_count
    and #2
    beq :+
    lda #SPR_EXPLODE2
    bne :++                 ; always taken
:   lda #SPR_EXPLODE1
:   sta ptr+1               ; ptr+1 = running tile
    ldx #0                  ; OAM offset
    ldy #0                  ; row 0..1
@boom_row:
    lda gas_x
    sec
    sbc #4
    sta ptr                 ; ptr = running X
    lda #3                  ; 3 columns
    sta obj_h               ; borrow as a column counter
@boom_col:
    tya
    asl a
    asl a
    asl a
    asl a                   ; row * 16
    clc
    adc gas_y
    sec
    sbc #8 + 1              ; 8 px up, minus 1 for OAM's Y offset
    sta oam, x
    lda ptr+1
    sta oam+1, x
    clc
    adc #2
    sta ptr+1
    lda #GAS_PAL            ; explosion: always in front of everything
    sta oam+2, x
    lda ptr
    sta oam+3, x
    clc
    adc #8
    sta ptr
    inx
    inx
    inx
    inx
    dec obj_h
    bne @boom_col
    iny
    cpy #2
    bne @boom_row
@gas_done:

    ; ---- rock: slots 11-12 (oam+44), behind the trees like the grill ---------
    lda #$FF
    sta oam+44
    sta oam+48
    lda rock_on
    beq :+
    lda #OBJ_GROUND_Y
    sta ptr
    lda rock_x
    sta ptr+1
    lda #SPR_ROCK
    ldx #44
    ldy #ROCK_PAL | OAM_PRI_BEHIND
    jsr put_16x16
:
    ; ---- pellet bag: slots 13-14 (oam+52), behind the trees ------------------
    lda #$FF
    sta oam+52
    sta oam+56
    lda bag_on
    beq :+
    lda #OBJ_GROUND_Y
    sta ptr
    lda bag_x
    sta ptr+1
    lda #SPR_PELLETBAG
    ldx #52
    ldy #BAG_PAL | OAM_PRI_BEHIND
    jsr put_16x16
:

    ; grill: 3 sprites at slots 60-62
    ; Pick the art: idle, or one of two alternating frames (switching
    ; every 2 frames) for boost (flames) and fly.
    lda grill_state
    beq @art_idle
    cmp #GRILL_FLY
    beq @art_fly
    lda frame_count
    and #2
    beq :+
    lda #SPR_GRILLBURN2
    bne @art_done           ; always taken (tile numbers are never 0)
:   lda #SPR_GRILLBURN
    bne @art_done
@art_fly:
    lda frame_count
    and #2
    beq :+
    lda #SPR_GRILLFLY2
    bne @art_done
:   lda #SPR_GRILLFLY
    bne @art_done
@art_idle:
    lda #SPR_GRILL
@art_done:
    sta ptr+1               ; running tile

    ; Behind the background (trees) only while low enough to be in the
    ; ground band; in front when flying over the river and mountains.
    ldy #0                  ; Y = attribute byte: palette 0, in front
    lda grill_y
    cmp #GROUND_BAND_Y
    bcc :+
    ldy #OAM_PRI_BEHIND
:
    ldx #0
    lda grill_x
    sta ptr                 ; running X
@grill:
    lda grill_y
    sec
    sbc #1                  ; OAM Y is one line early
    sta oam+240, x
    lda ptr+1
    sta oam+241, x
    clc
    adc #2
    sta ptr+1
    tya                     ; attribute chosen above
    sta oam+242, x
    lda ptr
    sta oam+243, x
    clc
    adc #8
    sta ptr
    inx
    inx
    inx
    inx
    cpx #12
    bne @grill
    rts

; -----------------------------------------------------------------------------
; flicker_sprites: sprite flicker rotation.
; The NES draws at most 8 sprites on any scanline; extra ones (the highest
; OAM slots) simply vanish there. On the ground that can happen with an
; explosion (3 wide) + grill (3) + rock (2) + bag (2) + food (2).
; The standard fix: change the sprite order every frame so a DIFFERENT
; object is the one that drops out each time. Each one then shows on most
; frames and flickers, instead of one object disappearing for good.
;
; How it works here:
;   1. sprites_overflow checks whether any scanline has more than 8 sprites.
;   2. Food, rock, bag and grill are collected into flick_buf, then written
;      back to OAM slots 7-15 as one block. If there's no overflow they go in
;      the normal order; if there is, the starting group rotates each frame
;      (food, rock, bag, grill / rock, bag, grill, food / ...).
;   3. The grill's old slots (60-62) are hidden.
; The gas can / explosion (slots 0-5) and reflection (63) never move, so the
; explosion stays on top of everything. Reordering only when needed means
; overlapping sprites don't swap on top of each other the rest of the time.
; Cost: a few thousand CPU cycles, well within a frame.
; -----------------------------------------------------------------------------
flicker_sprites:
    jsr sprites_overflow
    lda #0                  ; no overflow: normal order
    bcc @order
    lda flicker_rot         ; overflow: next rotation, 0-3
    clc
    adc #1
    and #3
    sta flicker_rot
@order:
    sta ptr                 ; ptr = group to write first

    ; gather the 4 groups into flick_buf (36 bytes)
    ldx #7
:   lda oam+28, x           ; food (slots 7-8)
    sta flick_buf, x
    dex
    bpl :-
    ldx #15
:   lda oam+44, x           ; rock + bag (slots 11-14)
    sta flick_buf+8, x
    dex
    bpl :-
    ldx #11
:   lda oam+240, x          ; grill (slots 60-62)
    sta flick_buf+24, x
    dex
    bpl :-

    ; write them back to slots 7-15 (oam+28..+63), rotated
    ldy #28                 ; Y = OAM destination
    lda #4
    sta obj_h               ; groups left
@group:
    ldx ptr
    lda grp_len, x
    sta obj_x               ; bytes left in this group
    lda grp_start, x
    tax                     ; X = source in flick_buf
@byte:
    lda flick_buf, x
    sta oam, y
    inx
    iny
    dec obj_x
    bne @byte
    lda ptr                 ; next group, wrapping 3 -> 0
    clc
    adc #1
    and #3
    sta ptr
    dec obj_h
    bne @group

    lda #$FF                ; the grill now lives in slots 7-15: hide 60-62
    sta oam+240
    sta oam+244
    sta oam+248
    rts

; -----------------------------------------------------------------------------
; sprites_overflow: carry SET if some scanline has more than 8 sprites.
; All sprites are 16 px tall, and the busiest line is always the top line of
; some sprite, so: for each visible sprite i, count the sprites j whose
; 16 lines include sprite i's top line (0 <= y_i - y_j < 16). Hidden
; sprites (Y >= $EF) are skipped. 16 x 16 checks.
; -----------------------------------------------------------------------------
sprites_overflow:
    ldx #OVF_COUNT - 1
@outer:
    ldy ovf_list, x
    lda oam, y
    cmp #$EF
    bcs @next_i             ; hidden
    sta obj_y               ; y_i
    lda #0
    sta obj_w               ; count
    stx obj_x               ; save i
    ldx #OVF_COUNT - 1
@inner:
    ldy ovf_list, x
    lda oam, y
    cmp #$EF
    bcs @next_j             ; hidden
    sta obj_h               ; y_j
    lda obj_y
    sec
    sbc obj_h               ; y_i - y_j (wraps to 240+ if negative)
    cmp #16
    bcs @next_j             ; sprite j doesn't cover that line
    inc obj_w
@next_j:
    dex
    bpl @inner
    lda obj_w
    cmp #9
    bcs @yes                ; 9 or more on one line
    ldx obj_x               ; restore i
@next_i:
    dex
    bpl @outer
    clc
    rts
@yes:
    sec
    rts

; -----------------------------------------------------------------------------
; put_16x16: write a 16x16 object (two 8x16 sprites) into shadow OAM.
;   A = first tile, X = OAM offset, Y = attribute byte,
;   ptr = Y position, ptr+1 = X position.
; If the right half would be past the screen edge (X > 247) it's hidden,
; otherwise its X would wrap around to the left side.
; -----------------------------------------------------------------------------
put_16x16:
    sta oam+1, x            ; left tile
    clc
    adc #2
    sta oam+5, x            ; right tile
    tya
    sta oam+2, x
    sta oam+6, x
    lda ptr
    sec
    sbc #1                  ; OAM Y is one line early
    sta oam, x
    sta oam+4, x
    lda ptr+1
    sta oam+3, x
    clc
    adc #8
    sta oam+7, x
    bcc :+
    lda #$FF                ; wrapped past 255: hide the right half
    sta oam+4, x
:   rts

; -----------------------------------------------------------------------------
; build_meter: turn `pellets` into 16 meter tiles in hud_meter.
; Same idea as the Arduboy meter: two 1-line bars, where the top bar shows
; pellets/2 rounded up and the bottom bar pellets/2 rounded down, so a
; half-pellet shows as the top bar being 1 px longer. pellets is already in
; half-pellet units, so: bottom = pellets >> 1, top = bottom + (pellets & 1).
; Max 255 -> top 128 px, bottom 127 px = 16 tiles of 8 px.
; For each tile, take up to 8 px from each bar; tile = METER_BASE + 2*b + d.
; -----------------------------------------------------------------------------
build_meter:
    lda pellets
    lsr a                   ; A = pellets / 2, carry = the odd half
    sta m_bot
    adc #0                  ; + carry
    sta m_top
    ldx #0
@tile:
    lda m_bot               ; b = min(m_bot, 8)
    cmp #8
    bcc :+
    lda #8
:   sta m_b
    lda m_top               ; t = min(m_top, 8)
    cmp #8
    bcc :+
    lda #8
:   sec
    sbc m_b                 ; d = t - b (0 or 1)
    sta m_d
    lda m_b
    asl a                   ; 2*b
    clc
    adc m_d
    clc
    adc #METER_BASE
    sta hud_meter, x
    lda m_bot               ; use up this tile's pixels
    sec
    sbc m_b
    sta m_bot
    lda m_top
    sec
    sbc m_b
    sec
    sbc m_d
    sta m_top
    inx
    cpx #16
    bne @tile
    rts

; -----------------------------------------------------------------------------
; random: next pseudo-random number in A (0-255). Also sets the Z flag.
; A 16-bit Galois LFSR, the classic 6502 method: shift the 16-bit seed left
; one bit at a time; whenever a 1 falls out the top, XOR in a fixed pattern
; ($39). 8 shifts per call give 8 fresh bits. It cycles through all 65,535
; non-zero states before repeating. Clobbers Y. ~140 CPU cycles.
; -----------------------------------------------------------------------------
random:
    ldy #8
    lda seed
@bit:
    asl a                   ; shift low byte, top bit -> carry
    rol seed+1              ; carry into the high byte, its top bit -> carry
    bcc :+
    eor #$39                ; a 1 fell out: apply the feedback pattern
:   dey
    bne @bit
    sta seed
    cmp #0
    rts

; -----------------------------------------------------------------------------
; stir_random: called once per frame.
;   1. Advance the RNG, so how long you play changes every later number.
;   2. On a new button press, XOR the frame counter into the seed. The exact
;      frame a human presses a button is effectively random, so this keeps
;      the sequence unpredictable without costing anything noticeable
;      (it only does real work on frames where a button goes down).
; -----------------------------------------------------------------------------
stir_random:
    jsr random
    lda pad_prev
    eor #$FF                ; buttons that were up last frame...
    and pad                 ; ...and are down now = new presses
    sta pad_new
    beq @done
    lda seed+1
    eor frame_count
    sta seed+1
    ora seed                ; an LFSR stuck at 0 never recovers:
    bne @done
    inc seed                ; nudge it off zero
@done:
    lda pad
    sta pad_prev
    rts

; -----------------------------------------------------------------------------
; spawn_food: new food at the top, at a random X, as a random kind.
; -----------------------------------------------------------------------------
spawn_food:
    lda #FOOD_SPAWN_Y
    sta food_y
    lda #0
    sta food_sub
    jsr random              ; 0-255 -> need 0 to (MAX - MIN)
    cmp #FOOD_MAX_X - FOOD_MIN_X + 1
    bcc :+
    sbc #128                ; too big: fold back into range
:   clc
    adc #FOOD_MIN_X         ; shift into the safe area
    sta food_x
    jsr random
    and #7                  ; 0-7...
    cmp #6
    bcc :+
    sbc #4                  ; ...6,7 -> 2,3 so the result is 0-5
:   sta food_kind
    rts

; -----------------------------------------------------------------------------
; update_food: fall, catch, or miss. Port of the Arduboy drawFood().
; -----------------------------------------------------------------------------
update_food:
    ; ---- difficulty level from the score: 0-3 --------------------------------
    ldy #0
    lda score_bin
    cmp #5
    bcc @fall
    iny
    cmp #15
    bcc @fall
    iny
    cmp #25
    bcc @fall
    iny

    ; ---- fall: food_y.food_sub += speed (16-bit add, low byte first) ---------
@fall:
    lda food_sub
    clc
    adc fall_speed_lo, y
    sta food_sub
    lda food_y
    adc fall_speed_hi, y    ; carry from the fraction rolls into whole pixels
    sta food_y

    ; ---- caught? (food 16x16 vs grill 24x16 overlap test) --------------------
    ; Two boxes overlap on X when  food_x - 16 < grill_x < food_x + 16 + 8 ...
    ; done without overflow as: t = food_x + 16 - grill_x (wraps mod 256),
    ; overlap if 0 < t < 16 + 24. Same on Y with heights 16 and 16.
    lda food_x
    clc
    adc #16
    sec
    sbc grill_x
    beq @check_ground
    cmp #16 + 24
    bcs @check_ground
    lda food_y
    clc
    adc #16
    sec
    sbc grill_y
    beq @check_ground
    cmp #16 + 16
    bcs @check_ground
    jsr add_score           ; caught it
    lda #SFX_CATCH
    jsr sfx_play
    jmp spawn_food          ; (tail call: spawn_food's rts returns for us)

    ; ---- missed? ---------------------------------------------------------------
@check_ground:
    lda food_y
    cmp #FOOD_GROUND_Y
    bcc @done               ; still falling
    lda pellets
    sec
    sbc #MISS_COST
    bcs :+
    lda #0                  ; don't go below empty
:   sta pellets
    lda #SFX_MISS
    jsr sfx_play
    jmp spawn_food
@done:
    rts

; -----------------------------------------------------------------------------
; hit_grill: does the box (obj_x, obj_y, obj_w, obj_h) overlap the grill?
; Returns carry SET on a hit. Works on each axis separately:
;   if obj is right of the grill's left edge: hit if obj_x - grill_x < 24
;   otherwise:                                hit if grill_x - obj_x < obj_w
; Subtracting this way never overflows, even for objects at x 240-255.
; -----------------------------------------------------------------------------
hit_grill:
    lda obj_x
    sec
    sbc grill_x
    bcs @x_right            ; obj_x >= grill_x, A = distance
    eor #$FF                ; negate (carry is clear here, so +1 below)
    adc #1                  ; A = grill_x - obj_x
    cmp obj_w
    bcs @miss
    bcc @y                  ; always taken
@x_right:
    cmp #24                 ; grill width
    bcs @miss
@y:
    lda obj_y
    sec
    sbc grill_y
    bcs @y_below
    eor #$FF
    adc #1                  ; A = grill_y - obj_y
    cmp obj_h
    bcs @miss
    sec                     ; hit
    rts
@y_below:
    cmp #16                 ; grill height
    bcs @miss
    sec
    rts
@miss:
    clc
    rts

; -----------------------------------------------------------------------------
; lose_pellets / gain_pellets: change fuel by A, clamped to 0 / PELLET_MAX.
; -----------------------------------------------------------------------------
lose_pellets:
    sta obj_w               ; borrow as scratch
    lda pellets
    sec
    sbc obj_w
    bcs :+
    lda #0
:   sta pellets
    rts

gain_pellets:
    clc
    adc pellets
    bcc :+
    lda #PELLET_MAX         ; went past 255
:   sta pellets
    rts

; -----------------------------------------------------------------------------
; tick: sets Z (beq) on frames where the 4-frame "tick" timers count down.
; -----------------------------------------------------------------------------
tick:
    lda frame_count
    and #3
    rts

; -----------------------------------------------------------------------------
; update_hazards: unlock objects as the score climbs, using the score gates
; from the Arduboy drawGame():  score > 10 pellet bag, > 20 rock, > 30 gas can.
; Until its gate opens an object stays in its waiting state, so it isn't drawn
; and its spawn timer doesn't start counting.
; -----------------------------------------------------------------------------
update_hazards:
    lda score_bin
    cmp #BAG_GATE + 1       ; score > 10 ?
    bcc @done
    jsr update_bag
    lda score_bin
    cmp #ROCK_GATE + 1      ; score > 20 ?
    bcc @done
    jsr update_rock
    lda score_bin
    cmp #GAS_GATE + 1       ; score > 30 ?
    bcc @done
    jsr update_gas
@done:
    rts

; -----------------------------------------------------------------------------
; Rock: waits a random time, rolls in from the right along the ground at
; 1 px/frame, costs fuel if it hits the grill. Hit box is inset 4 px on the
; top and left like the original, so grazing it doesn't count.
; -----------------------------------------------------------------------------
reset_rock:
    lda #0
    sta rock_on
    jsr random
    and #ROCK_DELAY
    sta rock_timer
    rts

update_rock:
    lda rock_on
    bne @move
    jsr tick                ; waiting: count down every 4 frames
    bne @done
    lda rock_timer
    beq @appear
    dec rock_timer
@done:
    rts
@appear:
    lda #1
    sta rock_on
    lda #OBJ_ENTER_X
    sta rock_x
    rts
@move:
    lda rock_x
    sec
    sbc #ROCK_SPEED
    bcc reset_rock          ; rolled off the left edge
    sta rock_x
    clc
    adc #4
    sta obj_x
    lda #OBJ_GROUND_Y + 4
    sta obj_y
    lda #12
    sta obj_w
    sta obj_h
    jsr hit_grill
    bcc @done
    lda #ROCK_COST
    jsr lose_pellets
    lda #SFX_HIT
    jsr sfx_play
    jmp reset_rock

; -----------------------------------------------------------------------------
; Pellet bag: every 10 s, slides in from the right at 3 px/frame.
; Driving into it refuels.
; -----------------------------------------------------------------------------
update_bag:
    lda bag_on
    bne @move
    jsr tick
    bne @done
    lda bag_timer
    beq @appear
    dec bag_timer
@done:
    rts
@appear:
    lda #1
    sta bag_on
    lda #OBJ_ENTER_X
    sta bag_x
    rts
@move:
    lda bag_x
    sec
    sbc #BAG_SPEED
    bcc @gone               ; slid off the left edge
    sta bag_x
    sta obj_x
    lda #OBJ_GROUND_Y
    sta obj_y
    lda #16
    sta obj_w
    sta obj_h
    jsr hit_grill
    bcc @done
    lda #BAG_GAIN
    jsr gain_pellets
    lda #SFX_PICKUP
    jsr sfx_play
@gone:
    lda #0
    sta bag_on
    lda #BAG_DELAY
    sta bag_timer
    rts

; -----------------------------------------------------------------------------
; Gas can: waits 4-8 s, drops from under the HUD at a random X, explodes for
; half a second when it lands (the blast drifts left with the ground).
; Touching the can or the blast costs fuel and ends it early.
; -----------------------------------------------------------------------------
reset_gas:
    lda #GAS_WAIT
    sta gas_state
    jsr random
    and #GAS_DELAY_RND
    clc
    adc #GAS_DELAY_MIN
    sta gas_timer
    rts

update_gas:
    lda gas_state
    cmp #GAS_FALL
    beq @fall
    cmp #GAS_BOOM
    beq @boom
    ; ---- waiting ----
    jsr tick
    bne @done
    dec gas_timer
    bne @done
    lda #GAS_FALL           ; time's up: drop a can
    sta gas_state
    lda #FOOD_SPAWN_Y       ; same hidden start as food
    sta gas_y
    lda #0
    sta gas_sub
    jsr random              ; random X in the same safe range as food
    cmp #FOOD_MAX_X - FOOD_MIN_X + 1
    bcc :+
    sbc #128
:   clc
    adc #FOOD_MIN_X
    sta gas_x
@done:
    rts

@fall:
    lda gas_sub
    clc
    adc #GAS_SPEED_LO
    sta gas_sub
    lda gas_y
    adc #GAS_SPEED_HI
    cmp #OBJ_GROUND_Y
    bcc :+
    lda #OBJ_GROUND_Y       ; landed
    sta gas_y
    lda #SFX_EXPLODE
    jsr sfx_play
    lda #GAS_BOOM
    sta gas_state
    lda #GAS_BOOM_TIME
    sta gas_timer
    bne @collide            ; always taken
:   sta gas_y
    jmp @collide

@boom:
    dec gas_timer
    beq reset_gas           ; explosion over
    lda frame_count         ; drift left 1 px every 2 frames
    and #1
    bne @collide
    lda gas_x
    cmp #GRILL_MIN_X + 4    ; don't drift off the left edge (blast is drawn 4 px left)
    bcc @collide
    dec gas_x

@collide:
    lda gas_x
    sta obj_x
    lda gas_y
    sta obj_y
    lda #16
    sta obj_w
    sta obj_h
    jsr hit_grill
    bcc @done
    lda #GAS_COST
    jsr lose_pellets
    lda #SFX_HIT
    jsr sfx_play
    jmp reset_gas

; -----------------------------------------------------------------------------
; add_score: score + 1, carrying between decimal digits (999 rolls to 000).
; Called when the grill catches food.
; -----------------------------------------------------------------------------
add_score:
    inc score_bin           ; plain count for difficulty...
    bne :+
    dec score_bin           ; ...that stops at 255 instead of wrapping
:   ldx #2                  ; start at the ones digit
@digit:
    inc score_digits, x
    lda score_digits, x
    cmp #10
    bcc @done               ; no carry needed
    lda #0
    sta score_digits, x
    dex                     ; carry into the next digit to the left
    bpl @digit
@done:
    rts

; -----------------------------------------------------------------------------
; update_high: if score > high score, copy it. Compares digit by digit from
; the hundreds down, like comparing strings.
; -----------------------------------------------------------------------------
update_high:
    ldx #0
@cmp:
    lda score_digits, x
    cmp high_digits, x
    bcc @done               ; this digit is smaller -> score is lower
    bne @copy               ; bigger -> score is higher
    inx                     ; equal -> check the next digit
    cpx #3
    bne @cmp
@done:
    rts
@copy:
    ldx #2
:   lda score_digits, x
    sta high_digits, x
    dex
    bpl :-
    rts

; =============================================================================
; NMI - runs automatically at the start of every vblank, interrupting the
; main loop wherever it is. Vblank is short (~2270 CPU cycles), so only PPU
; work goes here. Registers we use are pushed and restored, or the main
; loop would find A and X changed under it.
;
; Three cases:
;   ppu_off set     a screen is being loaded: keep rendering off, nothing else
;   title/game over static screen, no splits; flash GAME OVER's color
;   playing         sprites (DMA), HUD values, scroll for the HUD band, and
;                   arm the first parallax IRQ
; =============================================================================
nmi:
    pha
    txa
    pha

    ; ---- loading a screen: keep rendering off, touch nothing else ------------
    ; (main code may be in the middle of PPUADDR/PPUDATA writes, so no
    ; PPUSTATUS read here, it would reset their address toggle)
    lda ppu_off
    beq :+
    lda #0
    sta PPUMASK
    sta MMC3_IRQ_OFF
    jmp @exit
:
    lda game_state
    cmp #STATE_PLAY
    bne :+
    jmp @play               ; (too far for a branch: they only reach +-127 bytes)
:
    ; ---- static screens (title, menus, game over, initials, top 10) ---------
    sta MMC3_IRQ_OFF        ; no parallax splits
    lda #0                  ; sprites (only shown on VIEW GRAPHICS)
    sta OAMADDR
    lda #>oam
    sta OAMDMA
    bit PPUSTATUS
    lda #>FLASH_ADDR
    sta PPUADDR
    lda #<FLASH_ADDR
    sta PPUADDR
    ldx #FLASH_ON           ; title: normal color
    lda game_state
    cmp #STATE_OVER
    bne :+
    lda frame_count         ; game over: off for 8 frames, on for 8
    and #8
    beq :+
    ldx #FLASH_OFF
:   stx PPUDATA
    lda game_state          ; initials screen: draw the 3 letters
    cmp #STATE_INITIALS
    bne :+
    lda #>INIT_LETTERS_ADDR
    sta PPUADDR
    lda #<INIT_LETTERS_ADDR
    sta PPUADDR
    lda init_tiles
    sta PPUDATA
    ldx #0
    stx PPUDATA             ; gap
    lda init_tiles+1
    sta PPUDATA
    stx PPUDATA
    lda init_tiles+2
    sta PPUDATA
:
    ; menu cursor: a column of tiles next to the items (arrow at the
    ; selected one). PPUCTRL bit 2 makes PPUDATA step DOWN 32 bytes (one row)
    ; per write instead of right 1.
    lda menu_count
    beq @no_menu
    lda #CTRL_VALUE | %00000100
    sta PPUCTRL
    lda menu_top+1
    sta PPUADDR
    lda menu_top
    sta PPUADDR
    ldx #0
@cursor:
    lda #0
    cpx menu_sel
    bne :+
    lda #ARROW_TILE
:   sta PPUDATA
    inx
    cpx menu_count
    beq @no_menu
    lda #0                  ; the row between two items
    sta PPUDATA
    jmp @cursor
@no_menu:
    lda #CTRL_VALUE         ; back to +1 per write
    sta PPUCTRL
    ; message line (MSG_LEN tiles), if this screen has one
    lda msg_addr+1
    beq @no_msg
    sta PPUADDR
    lda msg_addr
    sta PPUADDR
    ldx #0
:   lda msg_buf, x
    sta PPUDATA
    inx
    cpx #MSG_LEN
    bne :-
@no_msg:
    lda #CTRL_VALUE
    sta PPUCTRL
    ldx #MASK_BG_ONLY       ; sprites only on VIEW GRAPHICS
    lda game_state
    cmp #STATE_GFX
    bne :+
    ldx #MASK_VALUE
:   stx PPUMASK
    bit PPUSTATUS
    lda #0
    sta PPUSCROLL
    sta PPUSCROLL
    jmp @exit

    ; ---- playing ----------------------------------------------------------------
@play:

    lda #0
    sta OAMADDR
    lda #>oam
    sta OAMDMA

    ; ---- HUD: rewrite score, high score, meter and pause text (27 bytes) -----
    ; Must happen before the scroll is set: PPUADDR writes disturb it.
    bit PPUSTATUS           ; reset the PPUADDR write toggle
    lda #>HUD_SCORE_ADDR
    sta PPUADDR
    lda #<HUD_SCORE_ADDR
    sta PPUADDR
    ldx #0
:   lda score_digits, x
    clc
    adc #DIGIT_BASE         ; digit value -> digit tile
    sta PPUDATA
    inx
    cpx #3
    bne :-
    lda #>HUD_HIGH_ADDR
    sta PPUADDR
    lda #<HUD_HIGH_ADDR
    sta PPUADDR
    ldx #0
:   lda high_digits, x
    clc
    adc #DIGIT_BASE
    sta PPUDATA
    inx
    cpx #3
    bne :-
    lda #>HUD_METER_ADDR
    sta PPUADDR
    lda #<HUD_METER_ADDR
    sta PPUADDR
    ldx #0
:   lda hud_meter, x
    sta PPUDATA
    inx
    cpx #16
    bne :-

    lda #>HUD_PAUSE_ADDR    ; "PAUSE" or blanks (5 bytes)
    sta PPUADDR
    lda #<HUD_PAUSE_ADDR
    sta PPUADDR
    ldx #0                  ; X = 0 -> "PAUSE", 5 -> blanks
    lda paused
    bne :+
    ldx #5
:   lda pause_text, x
    sta PPUDATA
    inx
    cpx #5
    beq :+                  ; wrote 5 from "PAUSE"
    cpx #10
    bne :-
:
    ; ---- top of screen = HUD: no scroll, nametable 0, sprites hidden --------
    lda #CTRL_VALUE
    sta PPUCTRL
    lda #MASK_HUD
    sta PPUMASK
    bit PPUSTATUS           ; reset $2005 write toggle
    lda #0
    sta PPUSCROLL
    sta PPUSCROLL

    ; arm first split
    sta MMC3_IRQ_OFF
    lda #FIRST_SPLIT
    sta MMC3_IRQ_LAT
    sta MMC3_IRQ_RLD
    sta MMC3_IRQ_ON
    lda #0
    sta irq_index

@exit:
    inc frame_done
    pla
    tax
    pla
    rti

; =============================================================================
; IRQ - MMC3 scanline interrupt, during play only.
; Fires at each band boundary while the screen is being drawn. Changing the
; scroll here affects only the lines below, which is what gives each band
; its own speed. After setting up a band it re-arms the counter for the next
; boundary from split_gaps.
; irq_index 0 = HUD -> sky (also turns sprites back on), 1 = mountains,
; 2 = river, 3 = ground.
irq:
    pha
    txa
    pha
    sta MMC3_IRQ_OFF        ; acknowledge
    ldx irq_index
    bit PPUSTATUS
    lda scroll_band, x
    sta PPUSCROLL
    lda #CTRL_VALUE         ; nametable bit for this band
    ora scroll_hi, x
    sta PPUCTRL
    lda #MASK_VALUE         ; sprites on (only changes anything after the HUD)
    sta PPUMASK
    inx
    stx irq_index
    cpx #4
    bcs @done               ; last band set, no more splits this frame
    lda split_gaps, x
    sta MMC3_IRQ_LAT
    sta MMC3_IRQ_RLD
    sta MMC3_IRQ_ON
@done:
    pla
    tax
    pla
    rti

; =============================================================================
; VECTORS - the last 6 bytes of ROM: where the CPU goes on NMI, reset, IRQ.
; =============================================================================
.segment "VECTORS"
    .word nmi
    .word reset
    .word irq

; CHR-ROM: all tile graphics, read directly by the PPU.
.segment "CHARS"
    .incbin "../chr/tiles.chr"

; Menus / options screens and the sound engine. menus.asm must stay last:
; it changes how ca65 turns string characters into bytes (.charmap).
.include "sound.asm"
.include "menus.asm"
