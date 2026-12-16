# Unbricking Guide: Tenda W15E v2.0 / V2.1 (`10039966`)

If your router is stuck in a boot loop (e.g. `Unlzma Kernel Image Not enough space` / `LZMA ERROR 1 Reboot`), stock U-Boot (`Jul 31 2019`) is almost always still intact and can recover purely over **UART + TFTP** without desoldering or clipping onto the SPI flash chip.

---

## Hardware & Serial Setup

* **UART Header (`J7`, V2.1 PCB):** 4 unpopulated through-holes labeled `3.3V | TX | RX | GND` (left to right).
  * **Do NOT connect `3.3V`**—the router powers itself from `J3`.
  * Connect: `J7 TX` $\rightarrow$ Adapter `RXD`, `J7 RX` $\rightarrow$ Adapter `TXD`, `J7 GND` $\rightarrow$ Adapter `GND`.
* **Recommended Adapter:** **CH341A** (jumper off `P/S` for UART mode), **CP2102**, or **FT232RL** (3.3V TTL).
  * *Note:* Legacy PL2303 ("Controller D") adapters have a ~4–5% baud error at `128000` and often fail to register `Ctrl+C` or glitch on macOS.
* **Baud Rates:**
  * **U-Boot:** **`128000 8N1`** (no flow control)
  * **Linux Kernel / OpenWrt:** **`115200 8N1`**

---

## Method 1: UART + TFTP Recovery (No SPI Programmer Needed)

### 1. Configure Ethernet & Start TFTP Server
1. Connect an Ethernet cable between your PC and **Port 4 (`LAN`)** on the router.
2. Set your PC's Ethernet IPv4 to **`192.168.1.10`** (subnet mask `255.255.255.0`).
3. Start [scripts/tftp_unbrick.py](scripts/tftp_unbrick.py) serving your `initramfs-kernel.bin` (use `--unpack-uimage` if your image is LZMA-compressed `comp=3` instead of `lzma-loader` `comp=0`):
   ```bash
   sudo python3 scripts/tftp_unbrick.py bin/openwrt-ath79-generic-tenda_w15e-v2-initramfs-kernel.bin
   ```

### 2. Trigger U-Boot `upgrade_init`
1. Open your serial terminal at **`128000 8N1`**.
2. Power-cycle the router and press **`Ctrl+C`** during the `Hit ctrl+c: 2 1 0` countdown.
3. U-Boot (`192.168.1.1`) will automatically fetch `ramdisk.bin` from `192.168.1.10` to `0x80500000` and run `bootm`.
4. Once Linux starts, switch your serial terminal to **`115200 8N1`** to access the OpenWrt root shell.

### 3. Flash Permanent Firmware (`0x050000`)
Verify `/proc/mtd` shows `firmware` at `0x050000` (`00fa0000`) and `art` at `0xff0000` (`00010000`).

* **Option A — Flash OpenWrt permanently:**
  Copy `bin/openwrt-ath79-generic-tenda_w15e-v2-squashfs-sysupgrade.bin` to `/tmp/sysupgrade.bin` (via `ssh` or LuCI at `http://192.168.1.1`) and run:
  ```sh
  mtd -r write /tmp/sysupgrade.bin firmware
  ```
* **Option B — Restore Stock Tenda Firmware:**
  Strip the outer 64-byte `Tenda_upgrade` wrapper header first:
  ```bash
  dd if=US_W15EV2.0qu_V16.01.0.11\(3317\)_CN\&EN_TDE01.bin of=stock_stripped.bin bs=64 skip=1
  ```
  Transfer `stock_stripped.bin` to `/tmp/stock.bin` on the router and write it to `firmware` (`0x050000`):
  ```sh
  mtd -r write /tmp/stock.bin firmware
  ```
  *(Note: Never overwrite `mtd0` `u-boot` or `art` at `0xff0000`.)*

---

## Method 2: Direct SPI Flash via CH341A + SOP8 Clip (Hard-Brick Fallback)

If U-Boot itself is dead (blank UART at `128000` baud):
1. Power **OFF** and unplug the router (`J3`) and UART (`J7`).
2. Put the `P/S` jumper **ON** (pins 1–2) on the CH341A, insert the SOP8 adapter into the `25xx` ZIF slot, and clip onto the 8-pin `W25Q128` chip (red Pin 1 wire matching the chip's dot/notch).
3. Back up the full 16 MB flash twice and extract `art` (`0xff0000`):
   ```bash
   flashrom -p ch341a_spi -r backup1.bin
   flashrom -p ch341a_spi -r backup2.bin
   diff backup1.bin backup2.bin
   python3 scripts/dump_art_extractor.py backup1.bin art_factory.bin
   ```
4. Reconstruct a 16 MB image (`u-boot` + `u-boot-env` at `0x000000..0x050000`, firmware at `0x050000`, `art` at `0xff0000`) and write it with `flashrom -p ch341a_spi -w recovery_16mb.bin`.
