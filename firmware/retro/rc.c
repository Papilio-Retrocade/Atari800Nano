// Atari 800XL drive firmware for the Papilio Retrocade (PicoRV32, see src/retrocade/rv_sys.v)
//
// Serves D1:-D4: (ATR/XFD), a virtual XEX boot disk and cartridges. Adapted from the Tang Nano 20K firmware
// (nand2mario and the Atari800Nano authors): the SIO protocol, ATR/XFD geometry, XEX boot loader, cartridge
// type table and PBI fast disk are theirs. What changed: the SD card is not read with FatFs. Companion's
// sd_card mounts the images (menu file selectors 0-5) and this code reads and writes their 512 byte sectors
// through the sector interface of rv_sys.v. No OSD, no PC link, no USB host, no network.
#include <stdint.h>
#include <stdbool.h>
#include "pbi_disk.h"
#include "xex_loader.h"

#define REG(a) (*(volatile uint32_t *)(a))
#define reg_time        REG(0x02000050)
#define reg_cycle       REG(0x02000054)
#define reg_sio_tx      REG(0x02000080)
#define reg_sio_tx_stat REG(0x02000084)
#define reg_sio_rx      REG(0x02000088)
#define reg_sio_rx_stat REG(0x0200008c)
#define reg_sio_divisor REG(0x02000090)
#define reg_sio_diag    REG(0x02000098)
#define reg_virt_kbd    REG(0x020000a0)
#define reg_cart_mode   REG(0x020000a8)
#define reg_siocmd_a    REG(0x020000ac)
#define reg_siocmd_b    REG(0x020000b0)
#define reg_video_opts  REG(0x020000b4)
#define reg_core_ctl    REG(0x020000c4)   // R: [0] hold [1] core running [2] cold request; W: [0] hold, [1] clear cold request
#define reg_dbg         REG(0x020000c8)
#define reg_sd_cmd      REG(0x02000100)
#define reg_sd_sector   REG(0x02000104)
#define reg_sd_stat     REG(0x02000108)
#define reg_sd_mnt      REG(0x0200010c)
#define reg_sd_size(i)  REG(0x02000120 + 4 * (i))
#define sd_rbuf         ((volatile uint8_t *)0x02000400)
#define sd_wbuf8        ((volatile uint8_t *)0x02000600)
#define sd_rbuf32       ((volatile uint32_t *)0x02000400)
#define sd_wbuf32       ((volatile uint32_t *)0x02000600)

#define ATARI_RAM       0x00200000u   // Atari memory through DMA (see rv_sys.v)
#define PBI_ROM         0x003F2000u
#define CART_WINDOW     0x00400000u
#define CART_MAX_SIZE   0x00400000u

#define ATR_DRIVES 4
#define SRC_CART   4
#define SRC_XEX    5

// ── C library pieces the compiler may call ─────────────────────────────────────────────────
__attribute__((used)) void *memcpy(void *d, const void *s, unsigned n) {
    uint8_t *dd = d; const uint8_t *ss = s;
    while (n--) *dd++ = *ss++;
    return d;
}
__attribute__((used)) void *memset(void *p, int c, unsigned n) {
    uint8_t *pp = p;
    while (n--) *pp++ = (uint8_t)c;
    return p;
}
__attribute__((used)) int memcmp(const void *a, const void *b, unsigned n) {
    const uint8_t *x = a, *y = b;
    while (n--) { if (*x != *y) return *x - *y; x++; y++; }
    return 0;
}
__attribute__((used)) unsigned strlen(const char *s) { unsigned n = 0; while (*s++) n++; return n; }

// ── time ───────────────────────────────────────────────────────────────────────────────────
static inline uint32_t millis(void) { return reg_time; }
static void delay_us(uint32_t us) {
    uint32_t start = reg_cycle;
    uint32_t cycles = us * 29u;                  // 28.6875 MHz, rounded up
    while ((uint32_t)(reg_cycle - start) < cycles) { }
}
static void sio_poll(void);
static void delay_ms(uint32_t ms) {
    uint32_t t0 = millis();
    while (millis() - t0 < ms) { }
}

// ── Companion SD sector interface ───────────────────────────────────────────────────────────
// sd_xfer: one 512 byte sector of mounted image `src`. Returns 0 or -1 (timeout).
static uint16_t dbg_imgerr;
static int sd_xfer(int src, uint32_t sector, int write) {
    reg_sd_sector = sector;
    reg_sd_cmd = (uint32_t)src | (write ? 0x200u : 0x100u);
    uint32_t t0 = millis();
    for (;;) {
        if (reg_sd_stat & 2) return 0;
        if (millis() - t0 > 3000) { reg_sd_stat = 0; dbg_imgerr++; return -1; }     // write clears a stuck request
    }
}

static uint32_t img_size[6];         // size of the mounted image per source, 0 = nothing mounted
static int      cache_src = -1;
static uint32_t cache_sec;

static int load_sector(int src, uint32_t sec) {
    if (cache_src == src && cache_sec == sec) return 0;
    cache_src = -1;
    if (sd_xfer(src, sec, 0) != 0) return -1;
    cache_src = src; cache_sec = sec;
    return 0;
}

// byte-granular read of an image (like f_lseek + f_read)
static int img_read(int src, uint32_t off, uint8_t *buf, uint32_t len) {
    if (off + len > img_size[src]) return -1;
    while (len) {
        uint32_t sec = off >> 9, in = off & 511, n = 512 - in;
        if (n > len) n = len;
        if (load_sector(src, sec) != 0) return -2;
        for (uint32_t i = 0; i < n; i++) buf[i] = sd_rbuf[in + i];
        buf += n; off += n; len -= n;
    }
    return 0;
}

// byte-granular write (read-modify-write of the 512 byte sector)
static int img_write(int src, uint32_t off, const uint8_t *buf, uint32_t len) {
    if (off + len > img_size[src]) return -1;
    while (len) {
        uint32_t sec = off >> 9, in = off & 511, n = 512 - in;
        if (n > len) n = len;
        if (load_sector(src, sec) != 0) return -2;
        for (int i = 0; i < 128; i++) sd_wbuf32[i] = sd_rbuf32[i];
        for (uint32_t i = 0; i < n; i++) sd_wbuf8[in + i] = buf[i];
        cache_src = -1;
        if (sd_xfer(src, sec, 1) != 0) return -3;
        buf += n; off += n; len -= n;
    }
    return 0;
}

// ── drive state ─────────────────────────────────────────────────────────────────────────────
static bool     atr_mounted[ATR_DRIVES];
static uint16_t atr_sector_size[ATR_DRIVES] = {128, 128, 128, 128};
static uint16_t atr_hdr_off[ATR_DRIVES] = {16, 16, 16, 16};
static bool     atr_dd_fullboot[ATR_DRIVES];
static bool     xex_active;
static uint32_t xex_len;
static uint8_t  sio_sector_buf[256];
static uint8_t  sio_cmd_buf[5];
static uint8_t  pbi_on, pbi_done;
static uint32_t dbgw;
#ifdef RC_DEBUG
#define DBG(b) do { dbgw |= (b); reg_dbg = dbgw; } while (0)
#else
#define DBG(b) do { } while (0)
#endif
static uint16_t dbg_reads, dbg_writes, dbg_errors;
static uint16_t dbg_pcmd, dbg_psec, dbg_pres;
static uint16_t dbg_mnt, dbg_cmd, dbg_last, dbg_pbi;

static int mount_atr(int slot) {
    atr_mounted[slot] = false;
    uint32_t size = img_size[slot];
    if (size == 0) return 0;                           // ejected
    if (slot == 0 && xex_active) xex_active = false;   // an ATR takes D1: back
    uint8_t h[16];
    if (img_read(slot, 0, h, 16) != 0) return -1;
    uint16_t magic = h[0] | (h[1] << 8);
    if (magic != 0x0296) {
        // .xfd: raw sector dump, geometry from the size (same rules as the original firmware)
        if (size == 183936) atr_sector_size[slot] = 256;
        else if (size >= 128 && (size % 128) == 0) atr_sector_size[slot] = 128;
        else return -3;
        atr_hdr_off[slot] = 0;
        atr_dd_fullboot[slot] = false;
        atr_mounted[slot] = true;
        return 0;
    }
    atr_sector_size[slot] = h[4] | (h[5] << 8);
    if (atr_sector_size[slot] != 128 && atr_sector_size[slot] != 256) return -3;
    atr_hdr_off[slot] = 16;
    atr_dd_fullboot[slot] = (atr_sector_size[slot] == 256) && (((size - 16) % 256) == 0);
    atr_mounted[slot] = true;
    return 0;
}

// Sector -> file offset + wire length (DD boot sectors 1-3 are 128 B and packed, see the original firmware)
static uint32_t atr_sector_offset(int slot, uint32_t sector_num, int *len) {
    uint32_t base = atr_hdr_off[slot];
    if (atr_sector_size[slot] == 128 || sector_num <= 3) {
        *len = 128;
        return base + (sector_num - 1) * 128;
    }
    *len = 256;
    return base + (atr_dd_fullboot[slot] ? (sector_num - 1) * 256 : 384 + (sector_num - 4) * 256);
}

static int atr_read_sector(int slot, uint32_t sector_num, uint8_t *buf, int *sector_len) {
    if (!atr_mounted[slot]) return -1;
    int len;
    uint32_t offset = atr_sector_offset(slot, sector_num, &len);
    *sector_len = len;
    if (sector_num == 0 || offset + len > img_size[slot]) return -5;
    return img_read(slot, offset, buf, len) == 0 ? 0 : -2;
}

static int atr_write_sector(int slot, uint32_t sector_num, const uint8_t *buf, int len) {
    if (!atr_mounted[slot]) return -1;
    int expect;
    uint32_t offset = atr_sector_offset(slot, sector_num, &expect);
    if (len != expect) return -6;
    if (sector_num == 0 || offset + len > img_size[slot]) return -5;
    return img_write(slot, offset, buf, len) == 0 ? 0 : -2;
}

static int atr_format(int slot) {
    if (!atr_mounted[slot]) return -1;
    uint32_t base = atr_hdr_off[slot], total = img_size[slot];
    if (total < base) return -1;
    uint8_t zeros[128];
    memset(zeros, 0, sizeof zeros);
    for (uint32_t off = base; off < total; ) {
        uint32_t n = total - off > 128 ? 128 : total - off;
        if (img_write(slot, off, zeros, n) != 0) return -3;
        off += n;
    }
    return 0;
}

// ── XEX as a virtual boot disk on D1: ───────────────────────────────────────────────────────────
static int mount_xex(void) {
    xex_active = false;
    uint32_t size = img_size[SRC_XEX];
    if (size == 0) return 0;
    uint8_t h[2];
    if (img_read(SRC_XEX, 0, h, 2) != 0 || h[0] != 0xFF || h[1] != 0xFF) return -1;   // no $FFFF header
    xex_len = size;
    xex_loader_img[XEX_REMLO_OFF]  =  xex_len        & 0xFF;
    xex_loader_img[XEX_REMMID_OFF] = (xex_len >> 8)  & 0xFF;
    xex_loader_img[XEX_REMHI_OFF]  = (xex_len >> 16) & 0xFF;
    atr_mounted[0] = false;
    atr_sector_size[0] = 128;
    xex_active = true;
    return 0;
}

static int xex_read_sector(uint32_t sector_num, uint8_t *buf, int *sector_len) {
    *sector_len = 128;
    if (sector_num >= 1 && sector_num <= XEX_BLDCNT) {
        uint32_t base = (sector_num - 1) * 128;
        for (int i = 0; i < 128; i++) buf[i] = xex_loader_img[base + i];
        return 0;
    }
    if (sector_num >= XEX_FIRSTSEC) {
        uint32_t off = (sector_num - XEX_FIRSTSEC) * 128;
        for (int i = 0; i < 128; i++) buf[i] = 0;
        if (off < xex_len) {
            uint32_t n = xex_len - off;
            if (n > 128) n = 128;
            if (img_read(SRC_XEX, off, buf, n) != 0) return -2;
        }
        return 0;
    }
    return -1;
}

// ── cartridges ───────────────────────────────────────────────────────────────────────────────────
// CAR header type -> core CartLogic mode (rtl/common/a8core/cart_logic.vhd)
static const uint8_t car_type_map[][2] = {
    {1,0x01},  {2,0x21},  {8,0x0D},  {9,0x0B},  {10,0x0A}, {11,0x08},
    {12,0x30}, {13,0x31}, {14,0x32}, {15,0x04}, {17,0x0C}, {21,0x14},
    {22,0x0E}, {23,0x33}, {24,0x34}, {25,0x35}, {26,0x28}, {27,0x29},
    {28,0x2A}, {29,0x2B}, {30,0x2C}, {31,0x2D}, {32,0x2E},
    {33,0x38}, {34,0x39}, {35,0x3A}, {36,0x3B}, {37,0x3C}, {38,0x3D},
    {39,0x40},
    {40,0x23}, {41,0x02}, {42,0x03}, {43,0x09}, {44,0x05}, {45,0x06},
    {46,0x12}, {50,0x45}, {51,0x46}, {52,0x47},
    {54,0x24}, {55,0x25}, {56,0x26}, {57,0x16}, {58,0x17}, {59,0x15},
    {60,0x13}, {63,0x20}, {64,0x2F},
    {69,0x48}, {70,0x49},
    {75,0x10},
};

static uint8_t cart_mode_loaded;

// returns 0 with the data in the cart window and cart_mode_loaded set (0 = no cartridge)
static int load_cartridge(void) {
    cart_mode_loaded = 0;
    uint32_t fsize = img_size[SRC_CART];
    if (fsize == 0) return 0;                          // ejected
    uint8_t hdr[16];
    uint32_t data_off = 0, data_size = fsize;
    uint8_t mode = 0;
    if (fsize < 16 || img_read(SRC_CART, 0, hdr, 16) != 0) return -1;
    if (hdr[0] == 'C' && hdr[1] == 'A' && hdr[2] == 'R' && hdr[3] == 'T') {
        uint32_t car_type = ((uint32_t)hdr[4] << 24) | ((uint32_t)hdr[5] << 16) | ((uint32_t)hdr[6] << 8) | hdr[7];
        for (unsigned i = 0; i < sizeof(car_type_map) / 2; i++)
            if (car_type_map[i][0] == car_type) { mode = car_type_map[i][1]; break; }
        if (mode == 0) return -3;
        data_off = 16; data_size = fsize - 16;
    } else {
        switch (fsize) {                               // raw .rom: the size picks the mapper
            case 2048:  mode = 0x16; break;
            case 4096:  mode = 0x17; break;
            case 8192:  mode = 0x01; break;
            case 16384: mode = 0x21; break;
            default: return -4;
        }
    }
    if (data_size > CART_MAX_SIZE) return -5;
    // copy the cartridge data into the SDRAM cart window (through the core's DMA)
    uint32_t done = 0;
    while (done < data_size) {
        uint32_t off = data_off + done, sec = off >> 9, in = off & 511;
        uint32_t n = 512 - in;
        if (n > data_size - done) n = data_size - done;
        if (load_sector(SRC_CART, sec) != 0) return -2;
        // whole words where possible
        uint32_t i = 0;
        while (i < n) {
            if (((done + i) & 3) == 0 && (in + i) % 4 == 0 && n - i >= 4) {
                *(volatile uint32_t *)(CART_WINDOW + done + i) = *(volatile uint32_t *)(sd_rbuf + in + i);
                i += 4;
            } else {
                *(volatile uint8_t *)(CART_WINDOW + done + i) = sd_rbuf[in + i];
                i += 1;
            }
        }
        done += n;
    }
    cart_mode_loaded = mode;
    return 0;
}

// ── core control ──────────────────────────────────────────────────────────────────────────────────
static bool core_running(void) { return (reg_core_ctl & 2) != 0; }
static void core_hold(int on)  { reg_core_ctl = on ? 1 : 0; }

static void wait_core(uint32_t timeout_ms) {
    uint32_t t0 = millis();
    while (!core_running() && millis() - t0 < timeout_ms) { }
}

// Cold-boot the Atari: COLDST = 1 so the OS does a full start, then a clean reset pulse. keys: OPTION held
// (BASIC off) while booting an XEX.
static void cold_boot(bool hold_option) {
    reg_core_ctl = 2;                                  // clear a pending cold request (keeps the hold bit 0)
    if (core_running()) *(volatile uint8_t *)(ATARI_RAM + 0x0244) = 1;
    reg_virt_kbd = hold_option ? 0x4100 : 0;
    core_hold(1);
    delay_ms(30);
    reg_cart_mode = 0;                                 // power-cycle the cartridge latch (see the original firmware)
    delay_ms(1);
    reg_cart_mode = cart_mode_loaded;
    delay_ms(1);
    pbi_done = 0;
    core_hold(0);
    if (pbi_on) {                                      // the core's request bit restarts at 0: so must the ROM's served bit
        wait_core(100);
        uint8_t r = (reg_video_opts >> 8) & 1;             // idle state: served bit == request bit, whatever the core did on reset
        pbi_done = r;
        *(volatile uint8_t *)(PBI_ROM + PBI_P_DONE) = r;
        *(volatile uint8_t *)(PBI_ROM + PBI_P_RESULT) = 0;
    }
    if (hold_option) {
        wait_core(2000);
        // keep serving boot sector reads while OPTION is held
        uint32_t t0 = millis();
        while (millis() - t0 < 1500) sio_poll();
        reg_virt_kbd = 0;
    }
}

// ── SIO ────────────────────────────────────────────────────────────────────────────────────────────
static bool sio_rx_empty(void) { return (reg_sio_rx_stat & 0x100) != 0; }

static void sio_init(void) {
    reg_sio_divisor = 0x5D;
    for (int i = 0; i < 1024 && !sio_rx_empty(); i++) (void)reg_sio_rx;
}

static void sio_tx_byte(uint8_t b) {
    while (reg_sio_tx_stat & 0x200) { }
    reg_sio_tx = b;
}

static void sio_wait_tx_empty(void) {
    uint32_t start = reg_cycle;
    while (!(reg_sio_tx_stat & 0x100)) {
        if ((uint32_t)(reg_cycle - start) > 29u * 20000u) break;
    }
    delay_us(600);
}

static void sio_wait_cmd_high(void) {
    uint32_t start = reg_cycle;
    while (((reg_sio_diag >> 13) & 1) == 0) {
        if ((uint32_t)(reg_cycle - start) > 29u * 4000u) break;
    }
}

static uint8_t sio_checksum(const uint8_t *buf, int len) {
    uint8_t sum = 0;
    for (int i = 0; i < len; i++) {
        uint16_t t = (uint16_t)sum + buf[i];
        sum = (uint8_t)((t & 0xFF) + (t >> 8));
    }
    return sum;
}

static int sio_rx_data_frame(uint8_t *buf, int len) {
    int idx = 0;
    uint8_t checksum = 0;
    uint32_t start = millis();
    while (idx < len + 1) {
        if (millis() - start > 1000) return -1;
        if (!sio_rx_empty()) {
            uint16_t rx = reg_sio_rx;
            uint8_t byte = rx & 0xFF;
            if (((rx >> 8) & 0x7F) != 0) return -2;
            if (idx < len) {
                buf[idx] = byte;
                uint16_t t = (uint16_t)checksum + byte;
                checksum = (uint8_t)((t & 0xFF) + (t >> 8));
            } else {
                return checksum == byte ? 0 : -3;
            }
            idx++;
        }
    }
    return -4;
}

static void sio_process_command(void) {
    uint8_t device = sio_cmd_buf[0], cmd = sio_cmd_buf[1], aux1 = sio_cmd_buf[2], aux2 = sio_cmd_buf[3];
    if (sio_checksum(sio_cmd_buf, 4) != sio_cmd_buf[4]) { dbg_errors++; return; }
    if (device < 0x31 || device > 0x30 + ATR_DRIVES) return;
    int slot = device - 0x31;
    if (!atr_mounted[slot] && !(slot == 0 && xex_active)) return;   // an empty drive stays silent

    uint16_t sector = aux1 | (aux2 << 8);
    sio_wait_cmd_high();

    switch (cmd) {
    case 0x53: {                                        // STATUS
        delay_us(250); sio_tx_byte(0x41); sio_wait_tx_empty();
        uint8_t st[4];
        st[0] = 0x10 | (atr_sector_size[slot] == 256 ? 0x20 : 0);
        st[1] = 0xFF; st[2] = 0xE0; st[3] = 0x00;
        uint8_t sum = sio_checksum(st, 4);
        delay_us(250); sio_tx_byte(0x43); sio_wait_tx_empty();
        delay_us(250);
        for (int i = 0; i < 4; i++) sio_tx_byte(st[i]);
        sio_tx_byte(sum); sio_wait_tx_empty();
        break;
    }
    case 0x52: {                                        // READ SECTOR
        int sector_len = 128;
        delay_us(250); sio_tx_byte(0x41); sio_wait_tx_empty();
        int r = (slot == 0 && xex_active) ? xex_read_sector(sector, sio_sector_buf, &sector_len)
                                          : atr_read_sector(slot, sector, sio_sector_buf, &sector_len);
        if (r == 0) {
            uint8_t sum = sio_checksum(sio_sector_buf, sector_len);
            delay_us(250); sio_tx_byte(0x43); sio_wait_tx_empty();
            delay_us(250);
            for (int i = 0; i < sector_len; i++) sio_tx_byte(sio_sector_buf[i]);
            sio_tx_byte(sum); sio_wait_tx_empty();
            dbg_reads++; DBG(0x200);
        } else {
            dbg_errors++; DBG(0x400);
            delay_us(250); sio_tx_byte(0x45);
        }
        break;
    }
    case 0x57:                                          // WRITE SECTOR (with verify)
    case 0x50: {                                        // WRITE SECTOR
        int sector_len = (atr_sector_size[slot] == 128 || sector <= 3) ? 128 : 256;
        if (xex_active && slot == 0) { delay_us(250); sio_tx_byte(0x4E); break; }   // the XEX disk is read only
        delay_us(250); sio_tx_byte(0x41); sio_wait_tx_empty();
        int r = sio_rx_data_frame(sio_sector_buf, sector_len);
        if (r == 0) {
            delay_us(250); sio_tx_byte(0x41); sio_wait_tx_empty();
            int wr = atr_write_sector(slot, sector, sio_sector_buf, sector_len);
            delay_us(250);
            if (wr == 0) { sio_tx_byte(0x43); dbg_writes++; DBG(0x800); }
            else         { sio_tx_byte(0x45); dbg_errors++; }
        } else {
            dbg_errors++;
            delay_us(250); sio_tx_byte(0x4E);
        }
        break;
    }
    case 0x21:                                          // FORMAT
    case 0x22: {
        int sector_len = (atr_sector_size[slot] == 256) ? 256 : 128;
        uint32_t data_size = atr_mounted[slot] ? img_size[slot] - atr_hdr_off[slot] : 0;
        if (!atr_mounted[slot] || (cmd == 0x22 && data_size != 1040u * 128u)) {
            dbg_errors++; delay_us(250); sio_tx_byte(0x4E); break;
        }
        delay_us(250); sio_tx_byte(0x41); sio_wait_tx_empty();
        int r = atr_format(slot);
        if (r != 0) dbg_errors++;
        memset(sio_sector_buf, 0xFF, sector_len);
        uint8_t sum = sio_checksum(sio_sector_buf, sector_len);
        delay_us(250); sio_tx_byte(r == 0 ? 0x43 : 0x45); sio_wait_tx_empty();
        delay_us(250);
        for (int i = 0; i < sector_len; i++) sio_tx_byte(sio_sector_buf[i]);
        sio_tx_byte(sum); sio_wait_tx_empty();
        break;
    }
    default:
        dbg_errors++;
        delay_us(250); sio_tx_byte(0x4E);
        break;
    }
}

static uint8_t sio_hw_last_seq;
static void sio_poll_hwcapture(void) {
    uint32_t b = reg_siocmd_b;
    uint8_t status = (b >> 8) & 0xff, seq = (b >> 16) & 0xff;
    if (!(status & 0x01)) return;
    if (seq == sio_hw_last_seq) return;
    sio_hw_last_seq = seq;
    uint32_t a = reg_siocmd_a;
    sio_cmd_buf[0] = a & 0xff; sio_cmd_buf[1] = (a >> 8) & 0xff;
    sio_cmd_buf[2] = (a >> 16) & 0xff; sio_cmd_buf[3] = (a >> 24) & 0xff;
    sio_cmd_buf[4] = b & 0xff;
    reg_siocmd_b = 0;
    while (!sio_rx_empty()) (void)reg_sio_rx;
    DBG(0x80);
    dbg_cmd++; dbg_last = (sio_cmd_buf[0] << 8) | sio_cmd_buf[1];
    sio_process_command();
    while (!sio_rx_empty()) (void)reg_sio_rx;
}


// ── debug line on the Atari screen (hex digits written into screen memory) ─────────────────────────
#ifdef RC_DEBUG
static void dbg_show(void) {
    static uint32_t last, beat;
    if (millis() - last < 250) return;
    last = millis();
    dbgw ^= 0x80000000u; reg_dbg = dbgw;
    if (!core_running()) return;
    uint16_t savmsc = *(volatile uint8_t *)(ATARI_RAM + 0x58) | (*(volatile uint8_t *)(ATARI_RAM + 0x59) << 8);
    if (savmsc >= 0x600) DBG(0x1000);
    if (savmsc < 0x600) return;
    uint16_t pk = (uint16_t)((*(volatile uint8_t *)(ATARI_RAM + 0x0600) << 8) | *(volatile uint8_t *)(ATARI_RAM + 0x02C8));
    uint16_t v[16] = { (uint16_t)beat++, (uint16_t)(reg_core_ctl & 7), dbg_mnt, (uint16_t)atr_mounted[0], (uint16_t)(img_size[0] >> 8),
                       dbg_cmd, dbg_last, dbg_pbi, dbg_reads, dbg_errors, dbg_imgerr, dbg_writes, dbg_pcmd, dbg_psec, dbg_pres, pk };
    uint32_t p = ATARI_RAM + savmsc + 40 * 20;
    for (int i = 0; i < 16; i++) {
        for (int n = 3; n >= 0; n--) {
            if (i == 1 && n > 0) continue;
            if (i == 3 && n > 0) continue;
            uint8_t d = (v[i] >> (4 * n)) & 15;
            *(volatile uint8_t *)(p++) = d < 10 ? 0x10 + d : 0x21 + d - 10;
        }
        *(volatile uint8_t *)(p++) = 0;
    }
}
#endif

// The PBI disk: the 6502 asks for a sector by flipping $D1FE, we answer inside the PBI ROM.
#define PBI_ROM_BYTES 0x800
static void pbi_poll(void) {
    if (!pbi_on || !core_running()) return;
    uint8_t req = (reg_video_opts >> 8) & 1;
    if (req == pbi_done) return;
    dbg_pbi++; DBG(0x100);
    uint32_t w0 = *(volatile uint32_t *)(ATARI_RAM + 0x0300);     // DDEVIC DUNIT DCOMND DSTATS
    uint32_t w2 = *(volatile uint32_t *)(ATARI_RAM + 0x0308);     // DBYTLO DBYTHI DAUX1 DAUX2
    uint8_t cmd = (w0 >> 16) & 0xff, res = 0;
    int slot = (int)((w0 >> 8) & 0xff) - 1;
    int len = (w2 & 0xff) | (((w2 >> 8) & 0xff) << 8);
    uint16_t sector = ((w2 >> 16) & 0xff) | (((w2 >> 24) & 0xff) << 8);
    dbg_pcmd = (uint16_t)(((w0 & 0xff) << 8) | cmd); dbg_psec = sector;
    if ((w0 & 0xff) == 0x31 && slot >= 0 && slot < ATR_DRIVES && (atr_mounted[slot] || (slot == 0 && xex_active))) {
        uint8_t *buf = sio_sector_buf;
        int n = 0;
        if (cmd == 0x53) {
            buf[0] = 0x10 | (atr_sector_size[slot] == 256 ? 0x20 : 0);
            buf[1] = 0xFF; buf[2] = 0xE0; buf[3] = 0x00;
            n = 4;
        } else if (cmd == 0x52) {
            int sl = 128;
            int r = (slot == 0 && xex_active) ? xex_read_sector(sector, buf, &sl) : atr_read_sector(slot, sector, buf, &sl);
            if (r == 0) n = sl;
        }
        if (n && n == len) {
            for (int i = 0; i < n; i += 4) {
                uint32_t v = buf[i] | (buf[i + 1] << 8) | (buf[i + 2] << 16) | ((uint32_t)buf[i + 3] << 24);
                *(volatile uint32_t *)(PBI_ROM + PBI_P_BUF + i) = v;
            }
            res = 1;
            dbg_reads++;
        }
    }
    dbg_pres = (uint16_t)((res << 8) | (len & 0xff));
    *(volatile uint8_t *)(PBI_ROM + PBI_P_RESULT) = res;
    pbi_done = req;
    *(volatile uint8_t *)(PBI_ROM + PBI_P_DONE) = req;
}

static void sio_poll(void) {
    pbi_poll();
    sio_poll_hwcapture();
}

// ── mount events from the menu ───────────────────────────────────────────────────────────────────────
static void handle_mounts(void) {
    uint32_t flags = reg_sd_mnt & 0x3F;
    if (!flags) return;
    DBG(0x20 | (flags << 16));
    reg_sd_mnt = flags;                                // clear what we are about to handle
    dbg_mnt = (dbg_mnt & 0xFF00) + 0x100 + flags;
    for (int i = 0; i < 6; i++) {
        if (!(flags & (1u << i))) continue;
        img_size[i] = reg_sd_size(i);
    }
    cache_src = -1;
    bool boot = false, boot_xex = false;
    for (int i = 0; i < 4; i++) {
        if (!(flags & (1u << i))) continue;
        if (mount_atr(i) == 0 && atr_mounted[i]) DBG(0x40);
        if (i == 0) boot = true;
    }
    if (flags & (1u << SRC_CART)) {
        if (load_cartridge() != 0) cart_mode_loaded = 0;
        boot = true;
    }
    if (flags & (1u << SRC_XEX)) {
        if (mount_xex() == 0 && xex_active) boot_xex = true;
        else boot = true;
    }
    if (boot_xex)  cold_boot(true);
    else if (boot) cold_boot(false);
}

int main(void) {
    DBG(1);
    sio_init();
    core_hold(0);
    reg_cart_mode = 0;
    // the PBI ROM (SDRAM 0x1F2000, between BASIC and the OS) needs the core running for DMA
    wait_core(20000);
    if (core_running()) DBG(2);
    pbi_on = 0;
    if (core_running()) {
        for (uint32_t i = 0; i < PBI_ROM_BYTES; i += 4) {
            uint32_t v = 0;
            for (int b = 3; b >= 0; b--) {
                uint32_t k = i + b;
                uint8_t c = k < sizeof pbi_disk_img ? pbi_disk_img[k] : (k >= PBI_P_DONE ? 0 : 0xFF);
                v = (v << 8) | c;
            }
            *(volatile uint32_t *)(PBI_ROM + i) = v;
        }
        DBG(4);
        pbi_on = 1;
        reg_video_opts = 0x10;                         // PBI disk present
        cold_boot(false);
        DBG(8);
    }
    DBG(16);
    for (;;) {
        sio_poll();
        handle_mounts();
#ifdef RC_DEBUG
        dbg_show();
#endif
        if (reg_core_ctl & 4) cold_boot(false);       // the menu's "Cold start"
    }
}
