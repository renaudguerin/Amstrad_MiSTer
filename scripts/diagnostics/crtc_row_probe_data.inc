; Texts and variables of crtc_row_probe.inc. The program ends here.
script_other:
    db 0

title_text:  db "DISK ",'0'+DISK," REV 1  TYPE ",0
run_text:    db "  RUN ",0
r12_text:    db "  R12=",0
status_text: db " ST=",0
check_text:  db "  CHECK ",0
passes_text: db "  "
    if PASSES > 9
        db '0'+PASSES/10
    endif
    db '0'+PASSES%10," PASSES",0
head_text:   db "   TRIAL                      A MASK LINE  B MASK LINE  HISTORY  OTHER  SLIP",0
none_text:   db "---- ----",0
key1_text:   db "HISTORY HAS ONE BIT PER PASS. 1 IS NOT A. TYPE 1 COUNTS HALF LINES.",0
key2_text:   db "PHOTO, THEN R RUNS AGAIN. * IS A CONTROL.",0
busy_text:   db "DISK ",'0'+DISK," MEASURING. PLEASE WAIT",0

mask:       dw 0
line:       dw 0
script:     dw 0
cursor:     dw 0
slip:       db 0
runs:       db 0
trial:      db 0
left:       db 0
wanted:     db 0
even_frame: db 0
type:       db 0
read_r12:   db 0
read_status: db 0
    assert $ < STATUS
