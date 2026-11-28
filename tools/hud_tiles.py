#!/usr/bin/env python3
"""
hud_tiles.py - one-off: add placeholder HUD / title tiles to chr/tiles.chr
and lay out the HUD in chr/bg.nam. Only writes into blank, unused tile slots.
Repaint the tiles in your CHR editor afterwards.

Tile order from HUD_BASE ($64):
  +0..+9    digits 0-9                    (color 3)
  +10..+24  letters A C D E G H I L M N O P R S T  (color 3)
  +25       copyright mark                 (color 3)
  +26..+42  meter pieces: tile = METER_BASE + 2*b + (t - b)
            t/b = pixels filled on the top/bottom fuel line (0-8)
  +43, +44  meter left cap, right cap
"""
HUD_BASE = 0x64
LETTERS = "ACDEGHILMNOPRST"
FONT = {  # 5x7, '#' = pixel
 '0':[".###.","#...#","#..##","#.#.#","##..#","#...#",".###."],
 '1':["..#..",".##..","..#..","..#..","..#..","..#..",".###."],
 '2':[".###.","#...#","....#","...#.","..#..",".#...","#####"],
 '3':["####.","....#","....#",".###.","....#","....#","####."],
 '4':["...#.","..##.",".#.#.","#..#.","#####","...#.","...#."],
 '5':["#####","#....","####.","....#","....#","#...#",".###."],
 '6':[".###.","#....","#....","####.","#...#","#...#",".###."],
 '7':["#####","....#","...#.","..#..",".#...",".#...",".#..."],
 '8':[".###.","#...#","#...#",".###.","#...#","#...#",".###."],
 '9':[".###.","#...#","#...#",".####","....#","....#",".###."],
 'A':[".###.","#...#","#...#","#####","#...#","#...#","#...#"],
 'C':[".###.","#...#","#....","#....","#....","#...#",".###."],
 'D':["####.","#...#","#...#","#...#","#...#","#...#","####."],
 'E':["#####","#....","#....","####.","#....","#....","#####"],
 'G':[".###.","#...#","#....","#.###","#...#","#...#",".####"],
 'H':["#...#","#...#","#...#","#####","#...#","#...#","#...#"],
 'I':[".###.","..#..","..#..","..#..","..#..","..#..",".###."],
 'L':["#....","#....","#....","#....","#....","#....","#####"],
 'M':["#...#","##.##","#.#.#","#.#.#","#...#","#...#","#...#"],
 'N':["#...#","##..#","#.#.#","#..##","#...#","#...#","#...#"],
 'O':[".###.","#...#","#...#","#...#","#...#","#...#",".###."],
 'P':["####.","#...#","#...#","####.","#....","#....","#...."],
 'R':["####.","#...#","#...#","####.","#.#..","#..#.","#...#"],
 'S':[".####","#....","#....",".###.","....#","....#","####."],
 'T':["#####","..#..","..#..","..#..","..#..","..#..","..#.."],
}
COPY = [".####.","#....#","#.##.#","#.#..#","#.##.#","#....#",".####."]

def tile_from(rows, color=3, x0=1, y0=0):
    px = [[0]*8 for _ in range(8)]
    for y, line in enumerate(rows):
        for x, ch in enumerate(line):
            if ch == '#':
                px[y0+y][x0+x] = color
    return px

def meter(t, b):
    px = [[0]*8 for _ in range(8)]
    for x in range(8):
        px[1][x] = px[6][x] = 3            # frame
    for x in range(t): px[2][x] = px[3][x] = 2   # top fuel line
    for x in range(b): px[4][x] = px[5][x] = 2   # bottom fuel line
    return px

def cap(col):
    px = [[0]*8 for _ in range(8)]
    for y in range(1, 7): px[y][col] = 3
    return px

def encode(px):
    p0 = bytes(sum(((v & 1) << (7-x)) for x, v in enumerate(r)) for r in px)
    p1 = bytes(sum(((v >> 1) << (7-x)) for x, v in enumerate(r)) for r in px)
    return p0 + p1

tiles = [tile_from(FONT[str(i)]) for i in range(10)]
tiles += [tile_from(FONT[c]) for c in LETTERS]
tiles.append(tile_from(COPY, x0=1))
for k in range(17):
    b, dt = k // 2, k % 2
    tiles.append(meter(b + dt, b))
tiles += [cap(7), cap(0)]

chr_ = bytearray(open("chr/tiles.chr", "rb").read())
nt = bytearray(open("chr/bg.nam", "rb").read())
used = set(nt[0:960]) | set(nt[1024:1984])
for i, px in enumerate(tiles):
    t = HUD_BASE + i
    assert t not in used and not any(chr_[t*16:t*16+16]), hex(t)
    chr_[t*16:t*16+16] = encode(px)

def tid(ch):
    if ch == ' ': return 0
    if ch.isdigit(): return HUD_BASE + int(ch)
    return HUD_BASE + 10 + LETTERS.index(ch)

def text(row, col, s):
    for i, ch in enumerate(s):
        nt[row*32 + col + i] = tid(ch)

# clear HUD rows 0-3 and the old moon spot, then move the moon to rows 6-7
for r in range(0, 8):
    for c in range(32):
        if r < 4 or nt[r*32+c] in (0x60, 0x61, 0x62, 0x63):
            nt[r*32+c] = 0 if r < 4 else 1
for r, c, t in ((6, 24, 0x60), (7, 24, 0x61), (6, 25, 0x62), (7, 25, 0x63)):
    nt[r*32+c] = t

text(1, 2, "SCORE 000")
text(1, 21, "HIGH 000")
text(3, 2, "PELLETS")
nt[3*32+10] = HUD_BASE + 43
for c in range(11, 27): nt[3*32+c] = HUD_BASE + 26     # empty meter
nt[3*32+27] = HUD_BASE + 44

# attributes (nametable 0): HUD rows 0-3 -> palette 3; moon quadrant
# (rows 6-7, cols 24-25) -> palette 3; old moon quadrant was in the HUD row.
for i in range(8): nt[960 + i] = 0xFF
a = 960 + 8 + 6
nt[a] = (nt[a] & ~0x30) | 0x30
open("chr/tiles.chr", "wb").write(chr_)
open("chr/bg.nam", "wb").write(nt)
print("DIGIT_BASE=$%02X LETTER_BASE=$%02X METER_BASE=$%02X last=$%02X" % (
    HUD_BASE, HUD_BASE+10, HUD_BASE+26, HUD_BASE+len(tiles)-1))
