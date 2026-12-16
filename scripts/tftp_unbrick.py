#!/usr/bin/env python3
"""TFTP recovery server for Tenda W15E v2 (U-Boot upgrade_init -> ramdisk.bin)."""

import argparse
import lzma
import socket
import struct
import zlib


def maybe_unpack_uimage(data: bytes) -> bytes:
    """Convert an LZMA-compressed uImage (comp=3) to uncompressed (comp=0)."""
    if len(data) < 64:
        return data
    magic, _, time_t, ih_size, load, ep, _, os_t, arch, img_t, comp = struct.unpack(
        ">IIIIIIIBBBB", data[:32]
    )
    if magic != 0x27051956 or comp != 3:
        return data

    name = data[32:64]
    raw = lzma.decompress(data[64 : 64 + ih_size])
    dcrc = zlib.crc32(raw) & 0xFFFFFFFF
    hdr_no_crc = (
        struct.pack(
            ">IIIIIIIBBBB", magic, 0, time_t, len(raw), load, ep, dcrc, os_t, arch, img_t, 0
        )
        + name
    )
    hcrc = zlib.crc32(hdr_no_crc) & 0xFFFFFFFF
    hdr = (
        struct.pack(
            ">IIIIIIIBBBB", magic, hcrc, time_t, len(raw), load, ep, dcrc, os_t, arch, img_t, 0
        )
        + name
    )
    print(f"[uImage] Unpacked LZMA ({ih_size} B) -> uncompressed comp=0 ({len(raw)} B)")
    return hdr + raw


def serve_client(payload: bytes, addr: tuple[str, int]) -> None:
    """Send payload over TFTP (RFC 1350) to a single U-Boot client."""
    total_blocks = (len(payload) // 512) + 1
    cs = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    cs.settimeout(5.0)
    block = 1
    last_pct = -1
    try:
        while True:
            start = (block - 1) * 512
            chunk = payload[start : start + 512]
            pkt = struct.pack("!HH", 3, block & 0xFFFF) + chunk
            for _ in range(5):
                cs.sendto(pkt, addr)
                try:
                    ack, raddr = cs.recvfrom(512)
                    if raddr == addr and len(ack) >= 4:
                        op, ack_blk = struct.unpack("!HH", ack[:4])
                        if op == 4 and ack_blk == (block & 0xFFFF):
                            break
                        if op == 5:
                            print(f"\n[TFTP] Client error: {ack[4:]}")
                            return
                except socket.timeout:
                    continue
            else:
                print(f"\n[TFTP] Timeout waiting for ACK {block}")
                return

            pct = (block * 100) // total_blocks
            if pct // 10 != last_pct // 10:
                last_pct = pct
                print(f"[TFTP] Progress: {pct}% (block {block}/{total_blocks})", flush=True)

            if len(chunk) < 512:
                print("[TFTP] Transfer complete!")
                return
            block += 1
    finally:
        cs.close()


def main() -> None:
    parser = argparse.ArgumentParser(
        description="TFTP recovery server for Tenda W15E v2 (serves ramdisk.bin to 192.168.1.1)."
    )
    parser.add_argument("file", help="Path to initramfs-kernel.bin to serve as ramdisk.bin")
    parser.add_argument("--host", default="192.168.1.10", help="Local IP to bind (default: 192.168.1.10)")
    parser.add_argument("--port", type=int, default=69, help="UDP port to bind (default: 69)")
    parser.add_argument(
        "--unpack-uimage",
        action="store_true",
        help="Decompress an LZMA uImage (comp=3) into comp=0 to bypass U-Boot LzmaDecode limits",
    )
    args = parser.parse_args()

    with open(args.file, "rb") as f:
        payload = f.read()
    if args.unpack_uimage:
        payload = maybe_unpack_uimage(payload)

    total_blocks = (len(payload) // 512) + 1
    print(f"Loaded {args.file} ({len(payload)} bytes, {total_blocks} blocks)")

    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    print(f"TFTP server listening on {args.host}:{args.port}...")

    while True:
        data, addr = srv.recvfrom(1024)
        if len(data) >= 2 and data[:2] == b"\x00\x01":
            fname = data[2:].split(b"\x00", 1)[0].decode(errors="replace")
            print(f"[TFTP] RRQ from {addr} for {fname!r}")
            serve_client(payload, addr)


if __name__ == "__main__":
    main()
