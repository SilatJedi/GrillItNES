#!/usr/bin/env python3
"""
ino2chr.py - convert GrillIt's Arduboy bitmaps into NES data.

Usage: python3 tools/ino2chr.py art/GrillIt.ino [--preview preview.png]

NOTE: chr/tiles.chr and the nametables are now hand-edited. This script
was used to bootstrap them and now refuses to run unless you pass --force,
which would OVERWRITE chr/tiles.chr, chr/bg.nam and src/sprites.inc with the
original Arduboy art (losing all edits, the HUD, moon, title and game-over
tiles). Keep it as a reference for the formats below.

Outputs:
  chr/tiles.chr    8 KB CHR-ROM
                   $0000-$0FFF background tiles (pattern table 0)
                   $1000-$1FFF sprite tiles, laid out for 8x16 mode (pattern table 1)
  chr/bg.nam       2 KB: two nametables (+ attribute tables) side by side,
                   copied to PPU $2000-$27FF at reset
  src/sprites.inc  ca65 constants: OAM tile bytes for each sprite/frame


FORMATS, IN BRIEF
-----------------
Arduboy bitmap: bytes are vertical 8-pixel columns ("pages"),
bit 0 = top pixel, `width` bytes per page, pages stacked top to bottom.
Bitmaps with a header start with two bytes: width, height.

NES tile (CHR): 8x8 pixels, 2 bits per pixel = 4 possible values (0-3),
each value an index into a 4-color palette (0 = transparent / backdrop).
Stored as 16 bytes: 8 bytes for bit 0 of each row ("plane 0"), then 8 bytes
for bit 1 ("plane 1"). In each byte the leftmost pixel is the highest bit.
A pattern table is 256 tiles (4 KB); the cartridge has two.

Nametable: 32x30 bytes, one tile index per 8x8 cell of the screen,
followed by a 64-byte attribute table. Each attribute byte covers a 32x32-px
block and packs four 2-bit palette numbers, one per 16x16 quadrant:
bits 0-1 top-left, 2-3 top-right, 4-5 bottom-left, 6-7 bottom-right.

8x16 sprites: each sprite uses a PAIR of tiles (even index = top, +1 =
bottom). In OAM, the tile byte's bit 0 picks the pattern table and bits 1-7
pick the pair, so the byte for pair starting at tile 2 in table $1000 is $03.
"""
import re
import sys
import os

# ---------------------------------------------------------------- parsing

def parse_arrays(src):
    """Find every `PROGMEM name[] = { ... };` array in the C source and
    return {name: [ints]}. Comments are stripped first because the .ino has
    ASCII-art previews (and the odd commented-out width/height) inside them."""
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    arrays = {}
    pat = re.compile(r"(?:uint8_t|unsigned\s+char)\s+PROGMEM\s+(\w+)\s*\[\]\s*=\s*\{(.*?)\};", re.S)
    for name, body in pat.findall(src):
        nums = re.findall(r"0x[0-9a-fA-F]+|\d+", body)
        arrays[name] = [int(n, 0) for n in nums]
    return arrays


class Bitmap:
    """1-bit image as a list of rows of 0/1."""
    def __init__(self, w, h, rows=None):
        self.w, self.h = w, h
        self.rows = rows or [[0] * w for _ in range(h)]

    @classmethod
    def from_arduboy(cls, data, w, h, frame=0):
        """Decode Arduboy column-byte data (without the w,h header).
        `frame` selects a later image in a multi-frame array (e.g. meat[])."""
        pages = (h + 7) // 8
        off = frame * w * pages
        bm = cls(w, h)
        for y in range(h):
            for x in range(w):
                b = data[off + (y >> 3) * w + x]
                bm.rows[y][x] = (b >> (y & 7)) & 1
        return bm

    def padded(self, w, h):
        """Copy onto a bigger blank canvas (top-left aligned). Tiles are 8x8
        and 8x16 sprites need heights in multiples of 16, so odd sizes get padded."""
        out = Bitmap(w, h)
        for y in range(min(h, self.h)):
            for x in range(min(w, self.w)):
                out.rows[y][x] = self.rows[y][x]
        return out

    def mirrored(self):
        """Left-right flip. Sprites can be flipped by hardware (OAM bit 6),
        but background tiles can't, so mirrored mountains are stored as copies."""
        return Bitmap(self.w, self.h, [list(reversed(r)) for r in self.rows])

    def tile(self, tx, ty):
        """8x8 tile as a list of 8 rows."""
        return [self.rows[ty * 8 + r][tx * 8:tx * 8 + 8] for r in range(8)]


def circle(size, radius):
    """Filled circle; stands in for the Arduboy's fillCircle() moon."""
    bm = Bitmap(size, size)
    c = (size - 1) / 2
    for y in range(size):
        for x in range(size):
            if (x - c) ** 2 + (y - c) ** 2 <= radius ** 2 + 0.5:
                bm.rows[y][x] = 1
    return bm


def encode_tile(tile, color=1, fill=0):
    """8 rows of 0/1 -> 16 CHR bytes. Set pixels use palette entry `color`,
    clear pixels use `fill` (0 = transparent/backdrop).

    Each pixel value v (0-3) is split across two bytes per row: bit 0 of v
    goes into plane 0, bit 1 into plane 1. Example: color=1, fill=3 gives
    set pixels = 01 and clear pixels = 11, i.e. plane 1 is all ones."""
    p0, p1 = [], []
    for row in tile:
        b0 = b1 = 0
        for px in row:
            v = color if px else fill
            b0 = (b0 << 1) | (v & 1)
            b1 = (b1 << 1) | (v >> 1)
        p0.append(b0)
        p1.append(b1)
    return bytes(p0 + p1)


EMPTY = [[0] * 8 for _ in range(8)]   # blank 8x8 tile

# ---------------------------------------------------------------- main

def main():
    # chr/tiles.chr and chr/bg.nam are now hand-edited. Never overwrite them
    # unless explicitly asked (the Makefile may still call this script).
    if "--force" not in sys.argv:
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        if os.path.exists(os.path.join(root, "chr/tiles.chr")):
            print("ino2chr: chr/tiles.chr is hand-edited, not regenerating "
                  "(use --force to overwrite)")
            os.utime(os.path.join(root, "chr/tiles.chr"))
            return
        sys.exit("ino2chr: chr/tiles.chr is missing; restore it from chr/tiles.bin "
                 "(or run with --force to regenerate the old Arduboy art)")
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    ino = sys.argv[1]
    preview = sys.argv[sys.argv.index("--preview") + 1] if "--preview" in sys.argv else None
    a = parse_arrays(open(ino).read())

    def headed(name, frame=0, pad_h=None):
        """Load an array whose first two bytes are width, height."""
        d = a[name]
        w, h = d[0], d[1]
        bm = Bitmap.from_arduboy(d[2:], w, h, frame)
        if pad_h:
            bm = bm.padded(w, pad_h)
        return bm

    # ------------------------------------------------ sprites ($1000, 8x16)
    # Each image is cut into 8-px-wide, 16-px-tall columns. Each column is
    # stored as a tile pair (top, bottom), columns left to right. In the asm,
    # column N of an image is therefore SPR_<NAME> + N*2.
    # The Arduboy masks aren't needed: NES sprite pixels of value 0 are
    # transparent automatically.
    spr_tiles = [EMPTY, EMPTY]          # pair 0 = blank
    spr_consts = []

    def add_sprite(const, bm):
        """Store as 8x16 column pairs. Returns OAM tile byte of first column."""
        assert bm.h % 16 == 0 and bm.w % 8 == 0, const
        first = len(spr_tiles)
        for strip in range(bm.h // 16):
            for tx in range(bm.w // 8):
                spr_tiles.append(bm.tile(tx, strip * 2))
                spr_tiles.append(bm.tile(tx, strip * 2 + 1))
        # 8x16 OAM tile byte: bit0 = 1 selects $1000, upper bits = even tile no.
        spr_consts.append((const, first | 1, bm.w // 8, bm.h // 16))

    for name in ["grill", "grillburn", "grillburn2", "grillfly", "grillfly2"]:
        add_sprite("SPR_" + name.upper(), headed(name))
    for i, food in enumerate(["HAM", "FISH", "BURGER", "PIZZA", "CHICKEN", "STEAK"]):
        add_sprite("SPR_MEAT_" + food, headed("meat", i))
    add_sprite("SPR_GASCAN", headed("gasCan"))
    add_sprite("SPR_PELLETBAG", headed("pelletBag"))
    add_sprite("SPR_ROCK", headed("rock"))
    add_sprite("SPR_EXPLODE1", headed("explode", 0, pad_h=32))
    add_sprite("SPR_EXPLODE2", headed("explode", 1, pad_h=32))
    add_sprite("SPR_MOON", circle(16, 7.5))
    add_sprite("SPR_MOON_REFLECT", circle(8, 2.5).padded(8, 16))
    assert len(spr_tiles) <= 256, "sprite table full"

    # ------------------------------------------------ background ($0000)
    # bg_tiles[i] is tile i in pattern table 0; bg_fill[i] is the palette
    # entry its clear pixels get (0 = see-through to the brown backdrop,
    # SKY = solid night sky). Tiles aren't de-duplicated, so each image
    # simply takes w/8 * h/8 new tiles.
    bg_tiles = [EMPTY]
    bg_fill = [0]
    SKY = 3                      # palette entry used to paint the sky opaque
    def add_bg(bm, fill=0):
        """Cut a bitmap into 8x8 tiles, append them, and return a 2D grid
        of their indices (rows of columns) ready to `place()` in the map."""
        grid = []
        for ty in range(bm.h // 8):
            row = []
            for tx in range(bm.w // 8):
                row.append(len(bg_tiles))
                bg_tiles.append(bm.tile(tx, ty))
                bg_fill.append(fill)
            grid.append(row)
        return grid

    # river bank dots and water (from the Arduboy drawRiver pattern)
    sky_idx = add_bg(Bitmap(8, 8), fill=SKY)[0][0]   # solid sky tile
    bank = Bitmap(8, 8)
    bank.rows[3][3] = bank.rows[2][5] = 1
    bank_idx = add_bg(bank)[0][0]
    water = Bitmap.from_arduboy(a["water"][2:], 8, 8)
    water_idx = add_bg(water)[0][0]

    # mountains: each mountain is two 39x16 halves joined edge to edge
    # (78 px, padded to 80 = 10 tiles). The two source halves plus their
    # mirrored versions combine into 4 different mountains (a-d).
    # fill=SKY paints the space around each peak with the sky color.
    def half(name, mirror=False):
        bm = Bitmap.from_arduboy(a[name], 39, 16)
        return bm.mirrored() if mirror else bm
    def join(left, right):
        rows = [l + r for l, r in zip(left.rows, right.rows)]
        return Bitmap(78, 16, rows).padded(80, 16)
    g_a = add_bg(join(half("traegerMountain2", True), half("traegerMountain1", True)), fill=SKY)
    g_b = add_bg(join(half("traegerMountain1"), half("traegerMountain2")), fill=SKY)
    g_c = add_bg(join(half("traegerMountain1"), half("traegerMountain1", True)), fill=SKY)
    g_d = add_bg(join(half("traegerMountain2", True), half("traegerMountain2")), fill=SKY)
    tree = add_bg(headed("bigTree"))
    assert len(bg_tiles) <= 256, "bg table full"

    # ------------------------------------------------ nametable layout
    # The world is 64 tiles wide (two 32-wide nametables) x 30 tall.
    # Tile rows (y = row * 8):
    #   0-11 sky, 12-13 mountains (rows 10-13 scroll as the mountain band),
    #   14-17 river (bank, water, water, bank), 18-29 ground; trees at 23-26.
    # Band edges must match the IRQ split lines in main.asm.
    nt = [[0] * 64 for _ in range(30)]   # two nametables side by side
    def place(grid, col, row):
        """Stamp a tile grid into the map; wraps horizontally at 64."""
        for r, line in enumerate(grid):
            for c, t in enumerate(line):
                nt[row + r][(col + c) % 64] = t

    # 4 mountains evenly spaced across 512 px: one per 16-column slot
    place(g_a, 3, 12)
    place(g_b, 19, 12)
    place(g_c, 35, 12)
    place(g_d, 51, 12)
    for c in range(64):
        nt[14][c] = bank_idx
        nt[15][c] = water_idx
        nt[16][c] = water_idx
        nt[17][c] = bank_idx
    # sky: rows 0-13 opaque; everything below shows the brown backdrop
    for r in range(14):
        for c in range(64):
            if nt[r][c] == 0:
                nt[r][c] = sky_idx
    for col in (6, 22, 38, 54):
        place(tree, col, 23)

    # attributes: palette per 16x16 area. 0 = sky/mountains, 1 = river, 2 = ground
    # (palette colors themselves are defined in main.asm's `palette:` table).
    # Bands are uniform across the width, so both nametables share one table.
    def pal_for_row(tile_row):
        if tile_row < 14: return 0
        if tile_row < 18: return 1
        return 2
    attr = bytearray(64)
    for ay in range(8):
        for ax in range(8):
            v = 0
            for q, (dx, dy) in enumerate([(0, 0), (1, 0), (0, 1), (1, 1)]):
                v |= pal_for_row(ay * 4 + dy * 2) << (q * 2)
            attr[ay * 8 + ax] = v

    # ------------------------------------------------ write files
    # CHR layout: background tiles padded to 4 KB, then sprite tiles padded
    # to the full 8 KB.
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    chr_data = bytearray()
    for t, fill in zip(bg_tiles, bg_fill):
        chr_data += encode_tile(t, 1, fill)
    chr_data += bytes(0x1000 - len(chr_data))
    for t in spr_tiles:
        chr_data += encode_tile(t)
    chr_data += bytes(0x2000 - len(chr_data))
    os.makedirs(os.path.join(root, "chr"), exist_ok=True)
    open(os.path.join(root, "chr/tiles.chr"), "wb").write(chr_data)
    with open(os.path.join(root, "chr/bg.nam"), "wb") as f:   # $2000 then $2400
        for n in (0, 1):
            f.write(bytes(sum((row[n * 32:(n + 1) * 32] for row in nt), [])) + bytes(attr))

    with open(os.path.join(root, "src/sprites.inc"), "w") as f:
        f.write("; Generated by tools/ino2chr.py - do not edit\n")
        f.write("; OAM tile byte for the first 8x16 column; next columns are +2 each\n\n")
        for const, tile, cols, rows in spr_consts:
            f.write(f"{const:<22}= ${tile:02X}   ; {cols}x{rows} sprites\n")

    print(f"bg tiles: {len(bg_tiles)}/256  sprite tiles: {len(spr_tiles)}/256")

    # Optional: render the background map to a PNG for a quick look without
    # building the ROM (needs Pillow; colors are approximate, sky not filled).
    if preview:
        from PIL import Image
        img = Image.new("RGB", (512, 240), (0, 0, 0))
        pal = [(110, 110, 110), (60, 120, 230), (60, 170, 60)]
        for ty in range(30):
            for tx in range(64):
                t = bg_tiles[nt[ty][tx]]
                col = pal[pal_for_row(ty)]
                for y in range(8):
                    for x in range(8):
                        if t[y][x]:
                            img.putpixel((tx * 8 + x, ty * 8 + y), col)
        img.resize((1024, 480), Image.NEAREST).save(preview)


if __name__ == "__main__":
    main()
