AS = ca65
LD = ld65
PY = python3
EMU = /Applications/Mesen.app/Contents/MacOS/Mesen

TARGET = game.nes
DBG = game.dbg
OBJ = build/main.o
CFG = mmc3.cfg

all: $(TARGET)

$(TARGET): $(OBJ) $(CFG)
	$(LD) -C $(CFG) $(OBJ) -o $(TARGET) --dbgfile $(DBG)

# Converter writes all three generated files in one run
# chr/tiles.chr: art/GrillIt.ino tools/ino2chr.py
# 	$(PY) tools/ino2chr.py art/GrillIt.ino
# chr/bg.nam src/sprites.inc: chr/tiles.chr

build/main.o: src/main.asm src/sprites.inc chr/tiles.chr chr/bg.nam
	@mkdir -p build
	$(AS) -g src/main.asm -o $(OBJ)

run: $(TARGET)
	$(EMU) $(TARGET)

clean:
	rm -rf build $(TARGET) $(DBG)
	e
.PHONY: all run clean
