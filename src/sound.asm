; =============================================================================
; sound.asm - a small sound engine: sound effects + music.
; Included at the end of main.asm.
;
; The NES sound chip (the APU) has 5 channels. This engine uses 4:
;   square 1  ($4000-$4003)  music melody
;   triangle  ($4008-$400B)  music bass
;   square 2  ($4004-$4007)  sound effects
;   noise     ($400C-$400F)  sound effects (hits, explosions)
; Music and effects never share a channel, so effects don't cut the music.
;
; Each frame the main loop calls sound_update, which advances whatever is
; playing by one frame (1/60 s).
;
; All sounds here are PLACEHOLDERS: short original blips and two simple
; tunes so every hook in the game has something to play. Replace the data
; (or swap in an engine such as FamiTone2 / GGSound with FamiTracker music)
; when the real audio is ready; the rest of the game only calls sfx_play,
; music_play, music_start, music_stop and music_pause.
; =============================================================================

; ---- APU registers ------------------------------------------------------------
SQ1_VOL   = $4000   ; duty (bits 6-7), length halt, constant volume, volume 0-15
SQ1_SWEEP = $4001
SQ1_LO    = $4002   ; period low 8 bits
SQ1_HI    = $4003   ; period high 3 bits (+ length counter; writing restarts the note)
SQ2_VOL   = $4004
SQ2_SWEEP = $4005
SQ2_LO    = $4006
SQ2_HI    = $4007
TRI_LIN   = $4008   ; triangle on/off ($FF = on, $80 = silent)
TRI_LO    = $400A
TRI_HI    = $400B
NOISE_VOL = $400C
NOISE_LO  = $400E   ; bits 0-3 noise pitch (0 = highest), bit 7 = "metallic" mode
NOISE_HI  = $400F
APU_STATUS = $4015  ; channel enables

; ---- Sound effect numbers (also the order on the SOUND FX screen) ------------
SFX_CATCH    = 0
SFX_MISS     = 1
SFX_HIT      = 2
SFX_EXPLODE  = 3
SFX_PICKUP   = 4
SFX_GAMEOVER = 5
SFX_MOVE     = 6
SFX_SELECT   = 7
SFX_COUNT    = 8

; ---- Songs ----------------------------------------------------------------------
SONG_TITLE = 0
SONG_GAME  = 1

.segment "ZEROPAGE"
; Two independent effect slots: slot 0 = square 2, slot 1 = noise. An
; effect goes to the slot of its channel, so a square effect (catch, miss...)
; and a noise effect (hit, explosion) can play at the same time.
sfx_ptr:      .res 4        ; next step: slot 0 at +0, slot 1 at +2
sfx_on:       .res 2        ; per slot: 1 = playing
sfx_hi:       .res 2        ; per slot: last value written to the HI register
                            ; (rewriting it restarts the waveform and clicks,
                            ; so we skip it when it hasn't changed)
snd_tmp:      .res 1
snd_y:        .res 1
ptr2:         .res 2        ; scratch pointer for the effect being read
mus_ptr:      .res 4        ; next note: square 1 (+0), triangle (+2)
mus_start:    .res 4        ; start of each channel's loop
mus_timer:    .res 4        ; frames left on the current note (+0 and +2 used)
music_song:   .res 1        ; song playing, $FF = none
music_on:     .res 1
music_paused: .res 1

.segment "CODE"

; -----------------------------------------------------------------------------
; apu_init: called once at reset. Enables the 4 channels, all silent.
; -----------------------------------------------------------------------------
apu_init:
    lda #%00001111          ; square 1, square 2, triangle, noise on
    sta APU_STATUS
    lda #$30                ; volume 0
    sta SQ1_VOL
    sta SQ2_VOL
    sta NOISE_VOL
    lda #$80                ; triangle off
    sta TRI_LIN
    lda #$08                ; sweep units off
    sta SQ1_SWEEP
    sta SQ2_SWEEP
    lda #$FF
    sta music_song
    rts

; -----------------------------------------------------------------------------
; sound_update: once per frame from the main loop.
; -----------------------------------------------------------------------------
sound_update:
    jsr sfx_update
    jmp music_update

; =============================================================================
; SOUND EFFECTS
; Data format: first byte = channel (0 square 2, 1 noise), then one 3-byte
; step per frame: VOL, LO, HI register values, ending with $FF.
;   square VOL: $B0 + volume (50% duty, constant volume)
;   square LO/HI: the note's period (see note_lo/note_hi below), HI | $08
;   noise  VOL: $30 + volume, LO: pitch 0-15 (higher = lower), HI: $08
; Each channel has its own slot. A new effect replaces only the one playing
; on the same channel; the other channel keeps going.
; =============================================================================

; sfx_play: start effect A. Keeps X and Y.
sfx_play:
    stx snd_tmp
    sty snd_y
    asl a
    tay
    lda sfx_table, y        ; ptr to the effect's data
    sta ptr2
    lda sfx_table+1, y
    sta ptr2+1
    ldy #0
    lda (ptr2), y           ; channel byte: 0 or 1
    asl a
    tax                     ; X = slot * 2 (index into sfx_ptr)
    lda ptr2                ; slot pointer = data + 1 (past the channel byte)
    clc
    adc #1
    sta sfx_ptr, x
    lda ptr2+1
    adc #0
    sta sfx_ptr+1, x
    txa
    lsr a
    tax                     ; X = slot
    lda #1
    sta sfx_on, x
    lda #$FF
    sta sfx_hi, x
    ldx snd_tmp
    ldy snd_y
    rts

; sfx_update: advance both slots one frame.
sfx_update:
    ldx #0                  ; slot 0: square 2
    jsr @slot
    ldx #1                  ; slot 1: noise
@slot:
    lda sfx_on, x
    beq @done
    txa
    asl a
    tay                     ; Y = pointer offset (slot * 2)
    lda sfx_ptr, y
    sta ptr2
    lda sfx_ptr+1, y
    sta ptr2+1
    ldy #0
    lda (ptr2), y           ; VOL, or $FF = finished
    cmp #$FF
    bne @step
    lda #0                  ; finished: stop and silence this channel
    sta sfx_on, x
    lda #$30
    cpx #0
    bne :+
    sta SQ2_VOL
    rts
:   sta NOISE_VOL
@done:
    rts
@step:
    cpx #0
    bne @noise
    sta SQ2_VOL
    iny
    lda (ptr2), y
    sta SQ2_LO
    iny
    lda (ptr2), y
    cmp sfx_hi, x
    beq @advance
    sta sfx_hi, x
    sta SQ2_HI
    jmp @advance
@noise:
    sta NOISE_VOL
    iny
    lda (ptr2), y
    sta NOISE_LO
    iny
    lda (ptr2), y
    cmp sfx_hi, x
    beq @advance
    sta sfx_hi, x
    sta NOISE_HI
@advance:
    txa                     ; slot pointer += 3
    asl a
    tay
    lda sfx_ptr, y
    clc
    adc #3
    sta sfx_ptr, y
    bcc :+
    lda sfx_ptr+1, y
    adc #0                  ; (carry is set here: +1)
    sta sfx_ptr+1, y
:   rts

; =============================================================================
; MUSIC
; Song data: each channel is a list of (note, frames) pairs. Note 0 = rest,
; 1-37 = C3..C6 (see note_lo/note_hi), $FF = jump back to the start (loop).
; The triangle plays an octave lower than the square for the same note
; number, which suits the bass line.
; =============================================================================

; music_play: start song A unless it's already playing.
music_play:
    cmp music_song
    bne music_start
    ldx music_on
    beq music_start
    rts

; music_start: (re)start song A from the beginning.
music_start:
    sta music_song
    asl a
    asl a
    tax                     ; 4 bytes per song in song_table
    lda song_table, x
    sta mus_ptr
    sta mus_start
    lda song_table+1, x
    sta mus_ptr+1
    sta mus_start+1
    lda song_table+2, x
    sta mus_ptr+2
    sta mus_start+2
    lda song_table+3, x
    sta mus_ptr+3
    sta mus_start+3
    lda #1                  ; first notes start on the next update
    sta mus_timer
    sta mus_timer+2
    sta music_on
    lda #0
    sta music_paused
    rts

music_stop:
    lda #0
    sta music_on
    lda #$FF
    sta music_song
music_silence:
    lda #$30
    sta SQ1_VOL
    lda #$80
    sta TRI_LIN
    rts

; music_pause: A = 1 pause (silent, position kept), 0 resume.
music_pause:
    sta music_paused
    cmp #0
    bne music_silence
    rts

music_update:
    lda music_on
    beq @done
    lda music_paused
    bne @done
    ldx #0                  ; square 1
    jsr @channel
    ldx #2                  ; triangle
@channel:
    dec mus_timer, x
    bne @done
@read:
    lda (mus_ptr, x)        ; note
    cmp #$FF
    bne @note
    lda mus_start, x        ; loop back to the start
    sta mus_ptr, x
    lda mus_start+1, x
    sta mus_ptr+1, x
    jmp @read
@note:
    tay                     ; Y = note number
    jsr @next_byte
    lda (mus_ptr, x)        ; length in frames
    sta mus_timer, x
    jsr @next_byte
    cpx #0
    bne @tri
    cpy #0                  ; ---- square 1
    bne :+
    lda #$30                ; rest
    sta SQ1_VOL
    rts
:   lda #$B6                ; 50% duty, constant volume 6
    sta SQ1_VOL
    lda note_lo, y
    sta SQ1_LO
    lda note_hi, y
    ora #$08
    sta SQ1_HI
    rts
@tri:
    cpy #0                  ; ---- triangle
    bne :+
    lda #$80                ; rest
    sta TRI_LIN
    rts
:   lda #$FF
    sta TRI_LIN
    lda note_lo, y
    sta TRI_LO
    lda note_hi, y
    ora #$08
    sta TRI_HI
@done:
    rts
@next_byte:                 ; mus_ptr[x] += 1
    inc mus_ptr, x
    bne :+
    inc mus_ptr+1, x
:   rts

.segment "RODATA"

; Square-wave periods for note 1-37 = C3..C6 (index 0 unused):
; period = 1789773 / (16 * frequency) - 1
note_lo:
    .byte 0
    .byte $56,$26,$F9,$CE,$A6,$80,$5C,$3A,$1A,$FB,$DF,$C4  ; C3-B3
    .byte $AB,$93,$7C,$67,$52,$3F,$2D,$1C,$0C,$FD,$EF,$E1  ; C4-B4
    .byte $D5,$C9,$BD,$B3,$A9,$9F,$96,$8E,$86,$7E,$77,$70  ; C5-B5
    .byte $6A                                              ; C6
note_hi:
    .byte 0
    .byte $03,$03,$02,$02,$02,$02,$02,$02,$02,$01,$01,$01
    .byte $01,$01,$01,$01,$01,$01,$01,$01,$01,$00,$00,$00
    .byte $00,$00,$00,$00,$00,$00,$00,$00,$00,$00,$00,$00
    .byte $00

; note numbers
N_C3=1
N_C4=13
N_D4=15
N_E4=17
N_F4=18
N_G4=20
N_A4=22
N_B4=24
N_C5=25
N_D5=27
N_E5=29
N_F5=30
N_G5=32
N_A5=34
N_B5=36
N_C6=37
N_G3=8
N_A3=10
REST=0
LOOP=$FF

sfx_table:
    .word sfx_catch, sfx_miss, sfx_hit, sfx_explode
    .word sfx_pickup, sfx_gameover, sfx_move, sfx_select

; catch: quick rising C-E-G-C
sfx_catch:
    .byte 0
    .byte $BF,$D5,$08, $BF,$D5,$08, $BF,$A9,$08, $BF,$A9,$08
    .byte $BF,$8E,$08, $BF,$8E,$08, $BA,$6A,$08, $B8,$6A,$08
    .byte $B5,$6A,$08, $B2,$6A,$08
    .byte $FF
; miss: falling G-E-C
sfx_miss:
    .byte 0
    .byte $BC,$1C,$09, $BC,$1C,$09, $BC,$1C,$09, $BB,$52,$09
    .byte $BB,$52,$09, $BB,$52,$09, $BA,$AB,$09, $B8,$AB,$09
    .byte $B6,$AB,$09, $B4,$AB,$09, $B2,$AB,$09
    .byte $FF
; hit: short noise thud
sfx_hit:
    .byte 1
    .byte $3F,$0A,$08, $3D,$0A,$08, $3B,$0B,$08, $39,$0C,$08
    .byte $37,$0C,$08, $35,$0D,$08, $33,$0D,$08, $31,$0E,$08
    .byte $FF
; explosion: long noise rumble
sfx_explode:
    .byte 1
    .byte $3F,$0C,$08, $3F,$0C,$08, $3F,$0D,$08, $3E,$0D,$08
    .byte $3E,$0D,$08, $3D,$0E,$08, $3D,$0E,$08, $3C,$0E,$08
    .byte $3B,$0E,$08, $3A,$0E,$08, $39,$0F,$08, $38,$0F,$08
    .byte $37,$0F,$08, $36,$0F,$08, $35,$0F,$08, $34,$0F,$08
    .byte $33,$0F,$08, $32,$0F,$08, $31,$0F,$08, $31,$0F,$08
    .byte $FF
; pellet bag: arpeggio up
sfx_pickup:
    .byte 0
    .byte $BE,$AB,$09, $BE,$AB,$09, $BE,$AB,$09, $BE,$D5,$08
    .byte $BE,$D5,$08, $BE,$D5,$08, $BE,$A9,$08, $BE,$A9,$08
    .byte $BE,$A9,$08, $BE,$8E,$08, $BE,$8E,$08, $BC,$8E,$08
    .byte $B8,$8E,$08, $B4,$8E,$08
    .byte $FF
; game over: slow descent G4-E4-C4-C3
sfx_gameover:
    .byte 0
    .byte $BC,$1C,$09, $BC,$1C,$09, $BC,$1C,$09, $BC,$1C,$09
    .byte $BC,$1C,$09, $BC,$1C,$09, $BC,$1C,$09, $BC,$1C,$09
    .byte $BB,$52,$09, $BB,$52,$09, $BB,$52,$09, $BB,$52,$09
    .byte $BB,$52,$09, $BB,$52,$09, $BB,$52,$09, $BB,$52,$09
    .byte $BA,$AB,$09, $BA,$AB,$09, $BA,$AB,$09, $BA,$AB,$09
    .byte $BA,$AB,$09, $BA,$AB,$09, $BA,$AB,$09, $BA,$AB,$09
    .byte $B9,$56,$0B, $B9,$56,$0B, $B8,$56,$0B, $B8,$56,$0B
    .byte $B7,$56,$0B, $B6,$56,$0B, $B5,$56,$0B, $B4,$56,$0B
    .byte $B3,$56,$0B, $B2,$56,$0B, $B1,$56,$0B, $B1,$56,$0B
    .byte $FF
; menu move: tick
sfx_move:
    .byte 0
    .byte $B6,$6A,$08, $B4,$6A,$08, $B2,$6A,$08
    .byte $FF
; menu select: blip up
sfx_select:
    .byte 0
    .byte $BA,$8E,$08, $BA,$8E,$08, $BA,$6A,$08, $BA,$6A,$08
    .byte $B8,$6A,$08, $B5,$6A,$08, $B2,$6A,$08
    .byte $FF

song_table:
    .word title_sq, title_tri
    .word game_sq, game_tri

; Title theme (placeholder): C major, 8 frames per eighth note
title_sq:
    .byte N_C5,8, N_E5,8, N_G5,8, N_E5,8, N_F5,8, N_A5,8, N_C6,16
    .byte N_G5,8, N_E5,8, N_C5,8, N_E5,8, N_D5,8, N_F5,8, N_G5,16
    .byte N_E5,8, N_G5,8, N_C6,8, N_G5,8, N_A5,8, N_F5,8, N_D5,16
    .byte N_C5,8, N_E5,8, N_D5,8, N_B4,8, N_C5,24, REST,8
    .byte LOOP
title_tri:
    .byte N_C4,32, N_F4,32, N_C4,32, N_G3,32
    .byte N_C4,32, N_F4,32, N_G3,32, N_C4,32
    .byte LOOP

; Game theme (placeholder): A minor, 6 frames per eighth note
game_sq:
    .byte N_A4,6, N_C5,6, N_E5,6, N_A5,6, N_G5,6, N_E5,6, N_C5,12
    .byte N_D5,6, N_F5,6, N_A5,6, N_F5,6, N_E5,6, N_C5,6, N_A4,12
    .byte N_A4,6, N_C5,6, N_E5,6, N_A5,6, N_B5,6, N_G5,6, N_E5,12
    .byte N_D5,6, N_E5,6, N_C5,6, N_B4,6, N_A4,18, REST,6
    .byte LOOP
game_tri:
    .byte N_A3,24, N_A3,24, N_D4,24, N_D4,24
    .byte N_A3,24, N_E4,24, N_D4,24, N_A3,24
    .byte LOOP
