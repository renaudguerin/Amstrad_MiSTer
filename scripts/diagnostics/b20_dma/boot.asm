; Start from Plus cartridge bank zero. Move the loader and unmodified
; AMSDOS payload to RAM before writing the payload's low-RAM destination.
        org 0
        di
        ld sp,0xBFF0
        ld bc,0x7FC0 : out (c),c ; Base 64 KiB configuration.
        ld bc,0x7F8A : out (c),c ; Keep lower ROM active for the copy.
        ld hl,loader
        ld de,0x9000
        ld bc,image_end-loader
        ldir
        jp 0x9000
loader:
        ld hl,0x9000+probe-loader
        ld de,0x3000
        ld bc,image_end-probe
        ldir
        ld bc,0x7F8E : out (c),c ; Disable ROMs before executing low RAM.
        jp 0x3000
probe:
        incbin "probe.bin"
image_end:
        ASSERT image_end-loader <= 0x1000
