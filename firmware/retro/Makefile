# Retrocade drive firmware. Toolchain: xPack riscv-none-elf-gcc (RISCV_BIN=path to its bin directory).
RISCV_BIN ?= /c/development/tools-dl/xpack-riscv-none-elf-gcc-13.2.0-2/bin
CC = $(RISCV_BIN)/riscv-none-elf-gcc
OBJCOPY = $(RISCV_BIN)/riscv-none-elf-objcopy
OBJDUMP = $(RISCV_BIN)/riscv-none-elf-objdump
CFLAGS = -Wall -Os -g -flto -ffunction-sections -fdata-sections -mabi=ilp32 -march=rv32i -msave-restore -ffreestanding -I.
LFLAGS = -mabi=ilp32 -march=rv32i -msave-restore -flto -Os -Wl,--build-id=none,-Bstatic,-T,baremetal.ld,--gc-sections -nostdlib
OUT = ../../src/retrocade

all: firmware.bin
	python ../bin2bram.py firmware.bin $(OUT) 4096

start.o: start.S
	$(CC) $(CFLAGS) -c $< -o $@
rc.o: rc.c pbi_disk.h xex_loader.h
	$(CC) $(CFLAGS) -c $< -o $@
firmware.elf: start.o rc.o baremetal.ld
	$(CC) $(LFLAGS) start.o rc.o -lgcc -o $@
firmware.bin: firmware.elf
	$(OBJCOPY) firmware.elf firmware.bin -O binary
	$(OBJDUMP) -d firmware.elf > disasm.txt
	$(RISCV_BIN)/riscv-none-elf-size firmware.elf
clean:
	rm -f *.o firmware.elf firmware.bin disasm.txt
