/* Patch code runs in place from the free flash right after the vendor image. Addresses come from build.py. */
SECTIONS {
    . = PATCH_FLASH;
    .text : { *(.text.hooks) *(.text*) *(.rodata*) }
    /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.eh_frame*) *(.note*) }
    .data : { *(.data*) *(.sdata*) }
    .bss : { *(.bss*) *(.sbss*) *(COMMON) }
}
