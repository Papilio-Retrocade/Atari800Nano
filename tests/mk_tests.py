# Test images for the Retrocade Atari core. Original test code, no Atari ROM content.
import struct
def atr(sectors_data, nsec=720, ssz=128):
    # 90K single density: boot sectors 1-3 are 128 bytes
    img = bytearray(nsec*128)
    for i,b in enumerate(sectors_data): img[i]=b
    paras = len(img)//16
    hdr = struct.pack('<HHHBBHH', 0x0296, paras & 0xFFFF, 128, paras>>16, 0, 0, 0).ljust(16,b'\0')
    return hdr+bytes(img)

def asm(*b): return bytes(b)
# ---- boot sector: header (flags=0, nsec=3, load=$0700, init=$0706) + code at $0706
def lda_imm(v): return asm(0xA9,v)
def sta(a): return asm(0x8D,a&255,a>>8)
def jmp(a): return asm(0x4C,a&255,a>>8)
# SIOV $E459, DCB at $0300
def dcb(cmd, sec, buf):
    c = b''
    for addr,val in [(0x300,0x31),(0x301,1),(0x302,cmd),(0x303,0x80 if cmd==0x57 else 0x40),
                     (0x304,buf&255),(0x305,buf>>8),(0x308,128),(0x309,0),(0x30A,sec&255),(0x30B,sec>>8),(0x306,0x0F),(0x307,0)]:
        c += lda_imm(val)+sta(addr)
    return c+asm(0x20,0x59,0xE4)  # JSR SIOV
code = b''
# fill $0680..$06FF with X^$5A  (LDX #0; loop: TXA; EOR #$5A; STA $0680,X; INX; CPX #$80; BNE)
code += asm(0xA2,0x00, 0x8A,0x49,0x5A,0x9D,0x80,0x06,0xE8,0xE0,0x80,0xD0,0xF5)
# read sector 100 into $0600 first (persistence check): signature at $0600 compare
code += dcb(0x52,100,0x0600)
# compare first byte of read with $A5 marker (written by earlier boot): LDA $0600; CMP #$A5; BEQ persisted
persisted_pos = len(code)
code += asm(0xAD,0x00,0x06, 0xC9,0xA5, 0xD0,0x03, 0x4C,0x00,0x00)   # BNE over a JMP to 'persisted' (patched later)
# first run: set marker $A5 in buffer $0680[0], write sector 100 from $0680, read back to $0600, compare
code += asm(0xA9,0xA5,0x8D,0x80,0x06)
code += dcb(0x57,100,0x0680)
code += dcb(0x52,100,0x0600)
code += asm(0xA2,0x00, 0xBD,0x00,0x06,0xDD,0x80,0x06,0xD0,0x0B,0xE8,0xE0,0x80,0xD0,0xF3)  # loop cmp -> BNE fail
first_pass = asm(0xA9,0xC4,0x8D,0xC8,0x02) + jmp(0x0000)   # green  (patched jmp)
fail = asm(0xA9,0x34,0x8D,0xC8,0x02) + jmp(0x0000)          # red
persisted = asm(0xA9,0x1C,0x8D,0xC8,0x02) + jmp(0x0000)     # yellow
base = 0x706
def addr(off): return base+off
code_len = len(code)
fp_off = code_len
code += first_pass
fail_off = len(code)
code += fail
pe_off = len(code)
code += persisted
code = bytearray(code)
# patch BEQ persisted, BNE fail in compare loop
jmp_at = persisted_pos+7   # JMP opcode; target patched below
code[jmp_at+1] = (0x706+pe_off)&255; code[jmp_at+2] = (0x706+pe_off)>>8
# the compare BNE (offset 0x0B) jumps to fail: find position
cmp_start = len(code)  # recompute: locate pattern
idx = bytes(code).rfind(bytes([0xA2,0x00,0xBD,0x00,0x06]))
bne_at = idx+9
code[bne_at] = (fail_off-(bne_at+1)) & 255
# fix: first_pass must follow loop exit, which falls through into first_pass directly (fp_off == after loop)
# patch loop-back BNE F3 relative is fine. patch the three JMP * (self loops)
for off in (fp_off+5, fail_off+5, pe_off+5):
    a = addr(off)
    code[off+0] = 0x4C; code[off+1]=a&255; code[off+2]=a>>8
code = bytes(code)
boot = bytes([0x00,0x03,0x00,0x07,0x06,0x07]) + b'\0\0' + code   # flags,nsec,load,init
# standard boot header: byte0 flags, byte1 sectors, bytes2-3 load addr, bytes4-5 init addr
boot = bytes([0,3,0x00,0x07,0x06,0x07]) + code[:0]  # placeholder replaced below
hdr6 = bytes([0,3,0x00,0x07,code and 0x06,0x07])
# the boot code begins at $0706 and falls through as init (JSR $0706 expects RTS first).
boot = bytes([0,3,0x00,0x07,0x06,0x07]) + code  # OS does JSR $0706; our code never returns
# fix addresses: code now at $0707
base_shift = 1
b2 = bytearray(boot)
for off in (fp_off+5, fail_off+5, pe_off+5):
    a = 0x706+off
    b2[6+off+1]=a&255; b2[6+off+2]=a>>8
# boot continues: after load, OS jumps to load+6 ($0706) = RTS init returns, then executes code at $0707? Real OS does JSR init then JMP load+... keep tail: run vector $0707
boot = bytes(b2)
open('rc-boot.atr','wb').write(atr(boot))
# ---- 8K cart (raw), $A000-$BFFF: run at $A008 area
cart = bytearray(8192)
body = lda_imm(0x86)+sta(0x02C8)+jmp(0xA005+0)  # placeholder
body = bytes([0xA9,0x86,0x8D,0xC8,0x02,0x4C,0x05,0xA0])  # JMP * at $A005
cart[0:len(body)] = body
# the init is at $A008 -> RTS
cart[8] = 0x60
cart[0x1FFA:0x1FFE] = bytes([0x00,0xA0, 0x00,0x04])   # run $A000, flags, option $04 (start cart)
cart[0x1FFE:0x2000] = bytes([0x08,0xA0])               # init $A008
open('rc-cart.rom','wb').write(cart)
# ---- XEX: segment $0600 sets colour then loops; run vector $02E0
seg = bytes([0xA9,0x74,0x8D,0xC8,0x02,0x4C,0x05,0x06])
xex = b'\xFF\xFF' + struct.pack('<HH',0x0600,0x0600+len(seg)-1)+seg + struct.pack('<HH',0x02E0,0x02E1)+bytes([0x00,0x06])
open('rc-test.xex','wb').write(xex)
print('done',len(boot))
