all: compile hex objdump

compiler_rt:
	echo 'comptime { _ = @import("std"); }' > build/dummy.zig
	zig build-lib build/dummy.zig \
	  -target riscv32-freestanding \
	  -mcpu=rocket_rv32+m+f+zba+zbb \
	  -fcompiler-rt \
		-femit-bin=build/libcompiler_rt.a \
	  -OReleaseSmall


compile: compiler_rt
	zig cc --target=riscv32-freestanding-none -mcpu=rocket_rv32+m+f+zba+zbb \
		-ffreestanding -nostdlib src/*.c src/init.S -Tsrc/linker.ld \
		-o build/main -fno-sanitize=undefined -I src \
		-Wimplicit-function-declaration ./build/libcompiler_rt.a \
		--no-warnings -Wa -MD -Os

qemu:
	qemu-system-riscv32 \
  	-M virt -serial stdio -display \
  	none -m 1024M -bios none \
  	-kernel build/main \
  	-cpu rv32,pmp=false -smp 1

qemu_gdb:
	qemu-system-riscv32 \
  	-machine virt \
  	-bios none \
  	-nographic \
  	-kernel build/main \
		-smp 1 \
		-m 1G -s -S

hex:
	@../elf_to_hex/elf_to_hex_32 build/main ../Mem32.mem
	@../elf_to_hex/elf_to_hex_32 build/main ../Mem32.hex
	@../elf_to_hex/elf_to_hex_64 build/main ../Mem64.hex
	@../elf_to_hex/elf_to_hex_128 build/main ../Mem128.hex
	@../elf_to_hex/elf_to_hex_256 build/main ../Mem256.hex

objdump:
	@echo "Objdump"
	riscv32-none-elf-objdump -D build/main > build/firmware.asm

clean:
	@echo "Clean"
	@rm -f ./build/*
