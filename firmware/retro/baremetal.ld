/* Retrocade drive firmware: 64 KB BSRAM at 0 (see src/retrocade/rv_sys.v). Stack grows down from 0x4000. */
MEMORY { RAM (RWX): ORIGIN = 0x00000, LENGTH = 16K }
ENTRY(_start)
SECTIONS
{
    .text : { start.o (.text) *(.text) *(.text*) _end = .; } >RAM
    .rodata : { . = ALIGN(4); *(.rodata) *(.rodata*) *(.srodata) *(.srodata*) . = ALIGN(4); } >RAM
    .data : { . = ALIGN(4); _sdata = .; *(.data) *(.data*) *(.sdata) *(.sdata*) . = ALIGN(4); _edata = .; } >RAM
    .bss : { . = ALIGN(4); _sbss = .; *(.bss) *(.bss*) *(.sbss) *(.sbss*) *(COMMON) . = ALIGN(4); _ebss = .; } >RAM
}
ASSERT(_ebss <= 0x3000, "firmware too large: less than 4 KB left for the stack")
