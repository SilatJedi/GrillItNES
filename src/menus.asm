; =============================================================================
; menus.asm - title menu, OPTIONS and its screens. Included at the end of
; main.asm (after all other data, because of the .charmap below).
;
;   TITLE     START / OPTIONS
;   OPTIONS   RESET HIGH SCORES  - restores the default top 10 (battery RAM)
;             VIEW GRAPHICS      - every sprite, animated, Left/Right to browse
;             SOUND FX           - play each sound effect
;             MUSIC              - play / stop each song
;             DEBUG              - preview initials entry, game over, top 10
;             EXIT               - back to the title
;
; Controls on every menu: Up/Down move the cursor, A or Start selects,
; B goes back one screen.
;
; How menu screens are drawn: with rendering off, the nametable is cleared
; (clear_nametable) and text is written from a small "script" (draw_texts).
; The cursor arrow and one 18-character message line are redrawn by the NMI
; every frame, so moving the cursor needs no screen reload.
; =============================================================================

; ---- Text ------------------------------------------------------------------------
; .charmap tells ca65 which tile to emit for each character in a string, so
; `.byte "START"` produces the font's tile numbers. Only A-Z, 0-9 and space
; exist in the font. Strings end with TEXT_END (space is tile 0, so 0 can't
; be the terminator).
.repeat 26, i
    .charmap $41 + i, LETTER_BASE + i
.endrepeat
.repeat 10, i
    .charmap $30 + i, DIGIT_BASE + i
.endrepeat
.charmap $20, 0
TEXT_END   = $FF
MSG_LEN    = 18             ; tiles in the message line (longest message:
                            ; "HIGH SCORES RESET", 17)
ARROW_TILE = $F0            ; '>' menu cursor

; TEXT row, col, "STRING" -> one draw_texts entry
.macro TEXT row, col, str
    .word $2000 + (row) * 32 + (col)
    .byte str, TEXT_END
.endmacro

; ---- More screens ------------------------------------------------------------
STATE_OPTIONS = 5
STATE_GFX     = 6
STATE_SFX     = 7
STATE_MUSIC   = 8
STATE_DEBUG   = 9

GFX_COUNT = 14              ; entries in the VIEW GRAPHICS list

.segment "ZEROPAGE"
; (menu_count, menu_sel, menu_top, msg_addr, debug_return are in main.asm)
options_sel:  .res 1        ; OPTIONS item to put the cursor on when coming back
gfx_index:    .res 1        ; VIEW GRAPHICS: which sprite
gfx_t:        .res 1        ; gfx_draw scratch: tile, columns, rows, ...
gfx_c:        .res 1
gfx_r:        .res 1
gfx_a:        .res 1
gfx_x0:       .res 1
gfx_x:        .res 1
gfx_y:        .res 1
gfx_n:        .res 1

.segment "BSS"
msg_buf:      .res MSG_LEN  ; message line tiles, drawn by the NMI

.segment "CODE"

; =============================================================================
; STATE DISPATCH
; run_state: jump to this frame's handler for game_state. The "RTS trick":
; push the handler's address minus 1, then rts "returns" into it. When the
; handler's own rts runs, it returns to whoever called run_state.
; =============================================================================
run_state:
    lda game_state
    asl a
    tax
    lda state_table+1, x
    pha
    lda state_table, x
    pha
    rts

; =============================================================================
; SHARED HELPERS
; =============================================================================

; clear_nametable: nametable 0 = blank tiles, every area palette 3 (text).
; Rendering must be off.
clear_nametable:
    bit PPUSTATUS
    lda #$20
    sta PPUADDR
    lda #$00
    sta PPUADDR
    ldx #0                  ; 960 blank tiles: 3 x 256 ...
    ldy #3
:   sta PPUDATA
    inx
    bne :-
    dey
    bne :-
    ldx #192                ; ... + 192
:   sta PPUDATA
    dex
    bne :-
    lda #$FF                ; 64 attribute bytes: palette 3 everywhere
    ldx #64
:   sta PPUDATA
    dex
    bne :-
    rts

; draw_texts: write the text script at (ptr). Each entry is a VRAM address
; (.word) followed by tiles and TEXT_END (see the TEXT macro); a .word 0
; ends the script. Rendering must be off.
draw_texts:
    ldy #1
    lda (ptr), y            ; address high byte
    beq @done               ; 0 = end of script
    bit PPUSTATUS
    sta PPUADDR
    dey
    lda (ptr), y
    sta PPUADDR
    ldy #2
@char:
    lda (ptr), y
    cmp #TEXT_END
    beq @next
    sta PPUDATA
    iny
    bne @char
@next:
    iny                     ; step past TEXT_END
    tya
    clc
    adc ptr                 ; ptr += Y (next entry)
    sta ptr
    bcc draw_texts
    inc ptr+1
    jmp draw_texts
@done:
    rts

; build_screen: A = new state, ptr = text script. Clears nametable 0, draws
; the text, sets the state. Rendering must be off (after screen_off).
build_screen:
    sta game_state
    jsr clear_nametable
    jmp draw_texts

; set_menu: A = item count, X = row of the first item, Y = cursor column.
; Items are on every 2nd row. Sets menu_top = $2000 + row*32 + column.
set_menu:
    sta menu_count
    lda #0
    sta menu_sel
    txa
    lsr a                   ; row / 8 = high byte offset (32 rows... 8 per page)
    lsr a
    lsr a
    clc
    adc #$20
    sta menu_top+1
    txa
    asl a                   ; (row * 32) & $FF
    asl a
    asl a
    asl a
    asl a
    sta menu_top
    tya
    ora menu_top            ; + column (the low 5 bits are free)
    sta menu_top
    rts

; menu_input: Up/Down move the cursor (wrapping, with a tick sound).
; Returns carry SET and A = selected item when A or Start is pressed.
menu_input:
    lda pad_new
    and #PAD_UP
    beq :+
    lda #SFX_MOVE
    jsr sfx_play
    dec menu_sel
    bpl :+
    ldx menu_count          ; past the top -> last item
    dex
    stx menu_sel
:   lda pad_new
    and #PAD_DOWN
    beq :+
    lda #SFX_MOVE
    jsr sfx_play
    inc menu_sel
    lda menu_sel
    cmp menu_count
    bcc :+
    lda #0                  ; past the bottom -> first item
    sta menu_sel
:   lda pad_new
    and #PAD_A | PAD_START
    beq @none
    lda #SFX_SELECT
    jsr sfx_play
    lda menu_sel
    sec
    rts
@none:
    clc
    rts

; back_pressed: Z clear (bne) if B was just pressed.
back_pressed:
    lda pad_new
    and #PAD_B
    rts

; set_msg: copy the TEXT_END-terminated string at X (low) / Y (high) into
; msg_buf, padded with blanks to MSG_LEN tiles.
set_msg:
    stx ptr
    sty ptr+1
    ldy #0
@copy:
    lda (ptr), y
    cmp #TEXT_END
    beq @pad
    sta msg_buf, y
    iny
    cpy #MSG_LEN
    bne @copy
    rts
@pad:
    lda #0
:   sta msg_buf, y
    iny
    cpy #MSG_LEN
    bne :-
    rts

; set_msg_line: A = high, X = low byte of the message line's VRAM address
set_msg_line:
    sta msg_addr+1
    stx msg_addr
    ldx #<str_blank
    ldy #>str_blank
    jmp set_msg

; =============================================================================
; TITLE MENU: START / OPTIONS
; =============================================================================

; title_menu_setup: called by show_title (rendering off) after the title
; nametable is loaded: draw the menu, start the title theme (it keeps
; going if it's already playing).
title_menu_setup:
    lda #<title_script
    sta ptr
    lda #>title_script
    sta ptr+1
    jsr draw_texts
    lda #2                  ; 2 items, first on row 16, cursor in column 11
    ldx #16
    ldy #11
    jsr set_menu
    lda #SONG_TITLE
    jmp music_play

title_frame:
    jsr menu_input
    bcc @done
    cmp #0
    bne :+
    jmp start_game          ; START
:   jmp go_options_fresh    ; OPTIONS (cursor on the first item)
@done:
    rts

; =============================================================================
; OPTIONS
; =============================================================================
; go_options_fresh: from the title - cursor on the first item.
go_options_fresh:
    lda #0
    sta options_sel
    ; fall through
; go_options: from an options screen (B / BACK) - cursor back on the item
; that was chosen to get there (options_sel).
go_options:
    jsr music_stop          ; the options screens are quiet (MUSIC plays
                            ; songs on request; they stop on leaving it)
    jsr screen_off
    lda #<options_script
    sta ptr
    lda #>options_script
    sta ptr+1
    lda #STATE_OPTIONS
    jsr build_screen
    lda #6                  ; 6 items from row 8, cursor in column 6
    ldx #8
    ldy #6
    jsr set_menu
    lda options_sel         ; (set_menu put it on item 0)
    sta menu_sel
    lda #>($2000 + 22*32 + 7)   ; message line: row 22
    ldx #<($2000 + 22*32 + 7)
    jsr set_msg_line
    jmp screen_on

options_frame:
    jsr back_pressed
    beq :+
    jmp go_title
:   jsr menu_input
    bcc @done
    sta options_sel         ; remember it for when we come back
    cmp #0
    bne :+
    jsr hs_reset            ; RESET HIGH SCORES
    ldx #<str_reset_done
    ldy #>str_reset_done
    jmp set_msg
:   cmp #1
    bne :+
    jmp go_gfx              ; VIEW GRAPHICS
:   cmp #2
    bne :+
    jmp go_sfx              ; SOUND FX
:   cmp #3
    bne :+
    jmp go_music            ; MUSIC
:   cmp #4
    bne :+
    jmp go_debug            ; DEBUG
:   jmp go_title            ; EXIT
@done:
    rts

; =============================================================================
; VIEW GRAPHICS - one sprite object at a time in the middle of the screen,
; animated like in the game. Left/Right browse, B back.
; =============================================================================
go_gfx:
    jsr screen_off
    lda #<gfx_script
    sta ptr
    lda #>gfx_script
    sta ptr+1
    lda #STATE_GFX
    jsr build_screen
    lda #$FF                ; hide every sprite
    ldx #0
:   sta oam, x
    inx
    bne :-
    lda #0
    sta gfx_index
    lda #>($2000 + 20*32 + 7)   ; sprite name: row 20
    ldx #<($2000 + 20*32 + 7)
    jsr set_msg_line
    jsr gfx_name
    jsr gfx_draw
    jmp screen_on

gfx_frame:
    jsr back_pressed
    beq :+
    jmp go_options
:   lda pad_new
    and #PAD_RIGHT
    beq :+
    lda #SFX_MOVE
    jsr sfx_play
    inc gfx_index
    lda gfx_index
    cmp #GFX_COUNT
    bcc @changed
    lda #0
    sta gfx_index
    beq @changed            ; always taken
:   lda pad_new
    and #PAD_LEFT
    beq @draw
    lda #SFX_MOVE
    jsr sfx_play
    dec gfx_index
    bpl @changed
    lda #GFX_COUNT - 1
    sta gfx_index
@changed:
    jsr gfx_name
@draw:
    jmp gfx_draw

gfx_name:
    ldx gfx_index
    ldy gfx_name_hi, x
    lda gfx_name_lo, x
    tax
    jmp set_msg

; gfx_draw: put the current object in OAM slots 0-7, centered around
; (128, 104). Animated objects alternate frames every 2 frames like the game.
gfx_draw:
    lda #$FF                ; clear slots 0-7
    ldx #31
:   sta oam, x
    dex
    bpl :-
    ldx gfx_index
    lda frame_count
    and #2
    beq :+
    lda gfx_tile2, x
    bne :++                 ; always taken
:   lda gfx_tile1, x
:   sta gfx_t
    lda gfx_cols, x
    sta gfx_c
    lda gfx_rows, x
    sta gfx_r
    lda gfx_pal, x
    sta gfx_a
    lda gfx_c               ; x0 = 128 - columns * 4
    asl a
    asl a
    sta gfx_n
    lda #128
    sec
    sbc gfx_n
    sta gfx_x0
    lda gfx_r               ; y = 104 - rows * 8, minus 1 for OAM
    asl a
    asl a
    asl a
    sta gfx_n
    lda #103
    sec
    sbc gfx_n
    sta gfx_y
    ldx #0                  ; OAM offset
@row:
    lda gfx_x0
    sta gfx_x
    lda gfx_c
    sta gfx_n
@col:
    lda gfx_y
    sta oam, x
    lda gfx_t
    sta oam+1, x
    clc
    adc #2                  ; next 8x16 column's tiles
    sta gfx_t
    lda gfx_a
    sta oam+2, x
    lda gfx_x
    sta oam+3, x
    clc
    adc #8
    sta gfx_x
    inx
    inx
    inx
    inx
    dec gfx_n
    bne @col
    lda gfx_y               ; next 16 px strip
    clc
    adc #16
    sta gfx_y
    dec gfx_r
    bne @row
    rts

; =============================================================================
; SOUND FX - pick an effect, A plays it
; =============================================================================
go_sfx:
    jsr screen_off
    lda #<sfx_script
    sta ptr
    lda #>sfx_script
    sta ptr+1
    lda #STATE_SFX
    jsr build_screen
    lda #SFX_COUNT          ; items from row 6, cursor in column 9
    ldx #6
    ldy #9
    jsr set_menu
    jmp screen_on

sfx_frame:
    jsr back_pressed
    beq :+
    jmp go_options
:   jsr menu_input
    bcc :+
    jmp sfx_play            ; A = the selected effect
:   rts

; =============================================================================
; MUSIC - play either song or stop
; =============================================================================
go_music:
    jsr screen_off
    lda #<music_script
    sta ptr
    lda #>music_script
    sta ptr+1
    lda #STATE_MUSIC
    jsr build_screen
    lda #3                  ; 3 items from row 9, cursor in column 9
    ldx #9
    ldy #9
    jsr set_menu
    jmp screen_on

music_frame:
    jsr back_pressed
    beq :+
    jmp go_options
:   jsr menu_input
    bcc @done
    cmp #2
    bne :+
    jmp music_stop          ; STOP
:   jmp music_start         ; A = SONG_TITLE (0) or SONG_GAME (1), from the top
@done:
    rts

; =============================================================================
; DEBUG - preview the initials entry, game over and top 10 screens. They run
; exactly as in the game, but return here instead of moving on, and the
; initials preview doesn't save anything.
; =============================================================================
go_debug:
    jsr screen_off
    lda #0
    sta debug_return
    lda #<debug_script
    sta ptr
    lda #>debug_script
    sta ptr+1
    lda #STATE_DEBUG
    jsr build_screen
    lda #4                  ; 4 items from row 9, cursor in column 7
    ldx #9
    ldy #7
    jsr set_menu
    jmp screen_on

debug_frame:
    jsr back_pressed
    beq :+
    jmp go_options
:   jsr menu_input
    bcc @done
    cmp #3
    bne :+
    jmp go_options          ; BACK
:   ldx #1
    stx debug_return
    cmp #0
    bne :+
    jmp go_initials         ; INITIALS ENTRY
:   cmp #1
    bne :+
    jmp game_over           ; GAME OVER (shows the last score)
:   jmp go_board            ; TOP TEN
@done:
    rts

.segment "RODATA"

state_table:                ; handler - 1 for each game_state (see run_state)
    .word title_frame-1, play_frame-1, over_frame-1, update_initials-1
    .word update_board-1, options_frame-1, gfx_frame-1, sfx_frame-1
    .word music_frame-1, debug_frame-1

str_blank:      .byte TEXT_END
str_reset_done: .byte "HIGH SCORES RESET", TEXT_END

title_script:
    TEXT 16, 13, "START"
    TEXT 18, 13, "OPTIONS"
    .word 0

options_script:
    TEXT 4, 12, "OPTIONS"
    TEXT 8, 8, "RESET HIGH SCORES"
    TEXT 10, 8, "VIEW GRAPHICS"
    TEXT 12, 8, "SOUND FX"
    TEXT 14, 8, "MUSIC"
    TEXT 16, 8, "DEBUG"
    TEXT 18, 8, "EXIT"
    TEXT 26, 8, "A SELECT  B BACK"
    .word 0

gfx_script:
    TEXT 3, 9, "VIEW GRAPHICS"
    TEXT 25, 7, "LEFT RIGHT  CHANGE"
    TEXT 26, 7, "B           BACK"
    .word 0

sfx_script:
    TEXT 3, 12, "SOUND FX"
    TEXT 6, 11, "CATCH"
    TEXT 8, 11, "MISS"
    TEXT 10, 11, "HIT"
    TEXT 12, 11, "EXPLOSION"
    TEXT 14, 11, "PELLET BAG"
    TEXT 16, 11, "GAME OVER"
    TEXT 18, 11, "MENU MOVE"
    TEXT 20, 11, "MENU SELECT"
    TEXT 25, 8, "A PLAY  B BACK"
    .word 0

music_script:
    TEXT 4, 13, "MUSIC"
    TEXT 9, 11, "TITLE THEME"
    TEXT 11, 11, "GAME THEME"
    TEXT 13, 11, "STOP"
    TEXT 25, 8, "A PLAY  B BACK"
    .word 0

debug_script:
    TEXT 4, 13, "DEBUG"
    TEXT 9, 9, "INITIALS ENTRY"
    TEXT 11, 9, "GAME OVER"
    TEXT 13, 9, "TOP TEN"
    TEXT 15, 9, "BACK"
    TEXT 25, 8, "A VIEW  B BACK"
    .word 0

; ---- VIEW GRAPHICS list -----------------------------------------------------
; Two tiles per entry: frames 1 and 2 (the same for still sprites).
; Columns = 8 px sprites across, rows = 16 px strips down.
gfx_name_lo:
    .byte <gn0, <gn1, <gn2, <gn3, <gn4, <gn5, <gn6, <gn7
    .byte <gn8, <gn9, <gn10, <gn11, <gn12, <gn13
gfx_name_hi:
    .byte >gn0, >gn1, >gn2, >gn3, >gn4, >gn5, >gn6, >gn7
    .byte >gn8, >gn9, >gn10, >gn11, >gn12, >gn13
gfx_tile1:
    .byte SPR_GRILL, SPR_GRILLBURN, SPR_GRILLFLY
    .byte SPR_MEAT_HAM, SPR_MEAT_FISH, SPR_MEAT_BURGER
    .byte SPR_MEAT_PIZZA, SPR_MEAT_CHICKEN, SPR_MEAT_STEAK
    .byte SPR_GASCAN, SPR_PELLETBAG, SPR_ROCK
    .byte SPR_EXPLODE1, SPR_MOON_REFLECT
gfx_tile2:
    .byte SPR_GRILL, SPR_GRILLBURN2, SPR_GRILLFLY2
    .byte SPR_MEAT_HAM, SPR_MEAT_FISH, SPR_MEAT_BURGER
    .byte SPR_MEAT_PIZZA, SPR_MEAT_CHICKEN, SPR_MEAT_STEAK
    .byte SPR_GASCAN, SPR_PELLETBAG, SPR_ROCK
    .byte SPR_EXPLODE2, SPR_MOON_REFLECT
gfx_cols:
    .byte 3, 3, 3,  2, 2, 2,  2, 2, 2,  2, 2, 2,  3, 1
gfx_rows:
    .byte 1, 1, 1,  1, 1, 1,  1, 1, 1,  1, 1, 1,  2, 1
gfx_pal:
    .byte 0, 0, 0,  1, 3, 1,  1, 1, 1
    .byte GAS_PAL, BAG_PAL, ROCK_PAL,  GAS_PAL, 2

gn0:  .byte "GRILL", TEXT_END
gn1:  .byte "GRILL BOOST", TEXT_END
gn2:  .byte "GRILL FLY", TEXT_END
gn3:  .byte "HAM", TEXT_END
gn4:  .byte "FISH", TEXT_END
gn5:  .byte "BURGER", TEXT_END
gn6:  .byte "PIZZA", TEXT_END
gn7:  .byte "CHICKEN", TEXT_END
gn8:  .byte "STEAK", TEXT_END
gn9:  .byte "GAS CAN", TEXT_END
gn10: .byte "PELLET BAG", TEXT_END
gn11: .byte "ROCK", TEXT_END
gn12: .byte "EXPLOSION", TEXT_END
gn13: .byte "MOON REFLECTION", TEXT_END
