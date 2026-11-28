#!/usr/bin/env python3
"""
leaderboard_screens.py - one-off: the rest of the alphabet + the initials
entry and high score table screens.

Adds placeholder letters B F J K Q V W X Y Z at background tiles $E6-$EF
(U is already at $E5) in the same 5x7 style as tools/hud_tiles.py - repaint
them to match your font. Writes chr/tiles.chr AND chr/tiles.bin.

Nametables (nametable 0, all palette 3):
  chr/initials.nam  NEW HIGH SCORE / SCORE 000 / ENTER YOUR INITIALS ...
                    the 3 letters (row 18, cols 14/16/18) and the score
                    digits (row 10, cols 17-19) are written by the game
  chr/board.nam     HIGH SCORES, ranks 1-10 on rows 6..24 (every 2nd row);
                    initials (cols 12-14) and scores (cols 18-20) are
                    written by the game from battery RAM
"""
FONT = {
 'B':["####.","#...#","#...#","####.","#...#","#...#","####."],
 'F':["#####","#....","#....","####.","#....","#....","#...."],
 'J':["..###","...#.","...#.","...#.","...#.","#..#.",".##.."],
 'K':["#...#","#..#.","#.#..","##...","#.#..","#..#.","#...#"],
 'Q':[".###.","#...#","#...#","#...#","#.#.#","#..#.",".##.#"],
 'V':["#...#","#...#","#...#","#...#","#...#",".#.#.","..#.."],
 'W':["#...#","#...#","#...#","#.#.#","#.#.#","##.##","#...#"],
 'X':["#...#","#...#",".#.#.","..#..",".#.#.","#...#","#...#"],
 'Y':["#...#","#...#",".#.#.","..#..","..#..","..#..","..#.."],
 'Z':["#####","....#","...#.","..#..",".#...","#....","#####"],
}
NEW = "BFJKQVWXYZ"
TILE = {c: 0x6E + i for i, c in enumerate("ACDEGHILMNOPRST")}
TILE['U'] = 0xE5
for i, c in enumerate(NEW):
    TILE[c] = 0xE6 + i
DIGIT = 0x64

chr_ = bytearray(open("chr/tiles.chr", "rb").read())
for c in NEW:
    t = TILE[c]
    assert not any(chr_[t*16:t*16+16]), hex(t)
    p = bytearray(8)
    for y, row in enumerate(FONT[c]):
        for x, ch in enumerate(row):
            if ch == '#':
                p[y] |= 1 << (6 - x)        # 1 px left margin, like hud_tiles
    chr_[t*16:t*16+16] = bytes(p + p)       # both planes = color 3
open("chr/tiles.chr", "wb").write(chr_)
open("chr/tiles.bin", "wb").write(chr_)

def tid(ch):
    if ch == ' ': return 0
    if ch.isdigit(): return DIGIT + int(ch)
    return TILE[ch]

def screen(lines):
    nt = bytearray(960)
    for row, col, s in lines:
        for i, ch in enumerate(s):
            nt[row*32 + col + i] = tid(ch)
    return nt + bytes([0xFF] * 64)

open("chr/initials.nam", "wb").write(screen([
    (7, 9, "NEW HIGH SCORE"),
    (10, 11, "SCORE 000"),
    (14, 6, "ENTER YOUR INITIALS"),
    (22, 8, "UP DOWN  LETTER"),
    (23, 8, "A B     NEXT BACK"),
    (25, 8, "START   DONE"),
]))
lines = [(3, 10, "HIGH SCORES"), (27, 10, "PRESS START")]
for i in range(10):
    rank = str(i + 1)
    lines.append((6 + 2*i, 10 - len(rank), rank))
open("chr/board.nam", "wb").write(screen(lines))
print("letters:", " ".join("%s=$%02X" % (c, TILE[c]) for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
