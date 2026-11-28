#!/usr/bin/env python3
"""
screens.py - one-off: build the title and game-over screens.

Adds the Arduboy appLogo (72x32) and the GAME OVER art (128x19, two frames)
to blank, unused background tile slots in chr/tiles.chr, and writes two
1 KB nametables (tile map + attributes) for nametable 0:
  chr/title.nam     mountain, logo, PRESS START, HIGH 000, (c) 2026 MADSON NOIR
  chr/gameover.nam  GAME OVER, SCORE 000, HIGH 000
Digits shown as 000 are rewritten by the game when the screen loads.

GAME OVER uses color 1 for the outline frame and color 2 for the inner
frame (3 where they overlap); the game flashes color 2 like the original.
Prints the tile numbers / digit positions main.asm uses.
"""
import os, sys
sys.path.insert(0, os.path.dirname(__file__))
from ino2chr import parse_arrays, Bitmap

FIRST_FREE = 0x91
LET = "ACDEGHILMNOPRST"; HUD = 0x64; COPY = 0x7D

a = parse_arrays(open("art/GrillIt.ino").read())
chr_ = bytearray(open("chr/tiles.chr", "rb").read())
game = open("chr/bg.nam", "rb").read()
used = set(game[0:960]) | set(game[1024:1984])
nxt = [FIRST_FREE]

def add_tiles(pixel):   # pixel(x, y) -> 0..3 ; returns grid of tile ids
    def make(w, h):
        grid = []
        for ty in range(h // 8):
            row = []
            for tx in range(w // 8):
                t = nxt[0]; nxt[0] += 1
                assert t not in used and not any(chr_[t*16:t*16+16]), hex(t)
                p0 = bytearray(8); p1 = bytearray(8)
                for y in range(8):
                    for x in range(8):
                        v = pixel(tx*8 + x, ty*8 + y)
                        p0[y] |= (v & 1) << (7 - x)
                        p1[y] |= (v >> 1) << (7 - x)
                chr_[t*16:t*16+16] = bytes(p0 + p1)
                row.append(t)
            grid.append(row)
        return grid
    return make

d = a["appLogo"]; logo = Bitmap.from_arduboy(d[2:], d[0], d[1])
logo_grid = add_tiles(lambda x, y: 3 if logo.rows[y][x] else 0)(72, 32)
d = a["gameover"]
go0 = Bitmap.from_arduboy(d[2:], 128, 19, 0).padded(128, 24)
go1 = Bitmap.from_arduboy(d[2:], 128, 19, 1).padded(128, 24)
go_grid = add_tiles(lambda x, y: go0.rows[y][x] | (go1.rows[y][x] << 1))(128, 24)

def tid(ch):
    if ch == ' ': return 0
    if ch == '@': return COPY
    if ch.isdigit(): return HUD + int(ch)
    return HUD + 10 + LET.index(ch)

def screen():
    return bytearray(960), bytearray([0xFF] * 64)   # all palette 3

def put(nt, row, col, grid):
    for r, line in enumerate(grid):
        for c, t in enumerate(line):
            nt[(row + r) * 32 + col + c] = t

def text(nt, row, col, s):
    for i, ch in enumerate(s): nt[row*32 + col + i] = tid(ch)

# ---- title
nt, attr = screen()
mtn = [list(game[12*32+19:12*32+29]), list(game[13*32+19:13*32+29])]
put(nt, 6, 11, mtn)                       # rows 6-7, cols 11-20
for ax in range(2, 6):                    # mountain quadrants -> palette 0
    attr[8 + ax] &= ~0xF0                 # attr row 1, bottom half (rows 6-7)
put(nt, 9, 11, logo_grid)                 # rows 9-12
text(nt, 18, 10, "PRESS START")
text(nt, 21, 12, "HIGH 000")              # digits at row 21, cols 17-19
text(nt, 25, 7, "@ 2026 MADSON NOIR")
open("chr/title.nam", "wb").write(nt + attr)

# ---- game over
nt, attr = screen()
put(nt, 10, 8, go_grid)                   # rows 10-12, cols 8-23
text(nt, 16, 11, "SCORE 000")             # digits at row 16, cols 17-19
text(nt, 18, 12, "HIGH 000")              # digits at row 18, cols 17-19
open("chr/gameover.nam", "wb").write(nt + attr)

open("chr/tiles.chr", "wb").write(chr_)
print("used tiles $%02X-$%02X" % (FIRST_FREE, nxt[0] - 1))
