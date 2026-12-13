#!/usr/bin/env python3
"""
Build a bootable Android Emulator ARM64 GPT system.img (vbmeta + super)
combining HyperOS 4 GSI `system` with base Android 17 emulator `system_dlkm` + `vendor`.
"""
import hashlib
import os
import shutil
import struct
import uuid
import zlib

ROOT = os.path.dirname(os.path.abspath(__file__))
BASE_SYSDIR = os.path.join(ROOT, "sdk/system-images/android-37.0/default/arm64-v8a")
HYPEROS_SYS = os.path.join(ROOT, "images/hyperos4/system.img")
OUT_SYSDIR = os.path.join(ROOT, "images/hyperos4_sysdir")

SECTOR = 512
ALIGN_BYTES = 1024 * 1024
ALIGN_SECTORS = ALIGN_BYTES // SECTOR


def align_up(val, align):
    return (val + align - 1) // align * align


def make_disabled_vbmeta():
    buf = bytearray(256)
    buf[0:4] = b"AVB0"
    struct.pack_into(">II", buf, 4, 1, 0)
    struct.pack_into(">Q", buf, 12, 0)
    struct.pack_into(">Q", buf, 20, 0)
    struct.pack_into(">I", buf, 28, 0)
    struct.pack_into(">I", buf, 120, 2)  # AVB_VBMETA_IMAGE_FLAGS_VERIFICATION_DISABLED
    release = b"avbtool 1.2.0"
    buf[128:128 + len(release)] = release
    return bytes(buf)


def extract_base_lp_partitions(base_img_path):
    wanted = {}
    with open(base_img_path, "rb") as f:
        super_off = 4096 * SECTOR
        f.seek(super_off + 4096 * 3)
        hdr = f.read(128)
        descs = [struct.unpack("<III", hdr[80 + i * 12:80 + (i + 1) * 12]) for i in range(4)]
        tsz = struct.unpack("<I", hdr[44:48])[0]
        tables = f.read(tsz)
        poff, pnum, pesz = descs[0]
        eoff, enum, eesz = descs[1]
        for i in range(pnum):
            p = tables[poff + i * pesz:poff + (i + 1) * pesz]
            name = p[:36].split(b"\x00", 1)[0].decode()
            attrs, fext, nexts, gidx = struct.unpack("<IIII", p[36:52])
            if name in ("system_dlkm", "vendor"):
                assert nexts == 1
                ex = tables[eoff + fext * eesz:eoff + (fext + 1) * eesz]
                nsect, ttype, tdata, tsrc = struct.unpack("<QIQI", ex[:24])
                f.seek(super_off + tdata * SECTOR)
                wanted[name] = f.read(nsect * SECTOR)
                print(f"Extracted base '{name}': {len(wanted[name]) / 1024 / 1024:.2f} MiB")
    return wanted


def build_lp_metadata(part_specs, super_size_bytes):
    max_meta_size = 65536
    meta_slots = 2
    lba_align = 4096

    part_tbl = bytearray()
    ext_tbl = bytearray()
    for idx, (name, start_sec, num_sec) in enumerate(part_specs):
        p = bytearray(52)
        nb = name.encode("ascii")
        p[:len(nb)] = nb
        struct.pack_into("<IIII", p, 36, 1, idx, 1, 1)
        part_tbl.extend(p)

        e = bytearray(24)
        struct.pack_into("<QIQI", e, 0, num_sec, 0, start_sec, 0)
        ext_tbl.extend(e)

    grp_tbl = bytearray()
    g0 = bytearray(48)
    g0[:7] = b"default"
    grp_tbl.extend(g0)

    g1 = bytearray(48)
    g1[:27] = b"emulator_dynamic_partitions"
    struct.pack_into("<IQ", g1, 36, 0, super_size_bytes - 4 * 1024 * 1024)
    grp_tbl.extend(g1)

    bdev_tbl = bytearray(64)
    struct.pack_into("<QIIQ", bdev_tbl, 0, 2048, ALIGN_BYTES, 0, super_size_bytes)
    bdev_tbl[24:29] = b"super"
    struct.pack_into("<I", bdev_tbl, 60, 0)

    tables = bytes(part_tbl + ext_tbl + grp_tbl + bdev_tbl)
    tables_sha = hashlib.sha256(tables).digest()

    poff = 0
    eoff = len(part_tbl)
    goff = eoff + len(ext_tbl)
    boff = goff + len(grp_tbl)

    hdr = bytearray(128)
    struct.pack_into("<IHHI", hdr, 0, 0x414C5030, 10, 0, 128)
    struct.pack_into("<I", hdr, 44, len(tables))
    hdr[48:80] = tables_sha
    struct.pack_into("<III", hdr, 80, poff, len(part_specs), 52)
    struct.pack_into("<III", hdr, 92, eoff, len(part_specs), 24)
    struct.pack_into("<III", hdr, 104, goff, 2, 48)
    struct.pack_into("<III", hdr, 116, boff, 1, 64)
    hdr[12:44] = hashlib.sha256(hdr).digest()

    meta_blob = bytes(hdr) + tables
    assert len(meta_blob) <= max_meta_size
    meta_padded = meta_blob + b"\x00" * (max_meta_size - len(meta_blob))

    geom = bytearray(52)
    struct.pack_into("<II", geom, 0, 0x616C4467, 52)
    struct.pack_into("<III", geom, 40, max_meta_size, meta_slots, lba_align)
    geom[8:40] = hashlib.sha256(geom).digest()
    geom_padded = bytes(geom) + b"\x00" * (4096 - len(geom))

    return geom_padded, meta_padded


def build_gpt_and_mbr(total_sectors, partitions):
    mbr = bytearray(512)
    mbr[446:462] = struct.pack(
        "<BBBBBBBBII", 0x00, 0x00, 0x02, 0x00, 0xEE, 0xFF, 0xFF, 0xFF, 1, min(0xFFFFFFFF, total_sectors - 1)
    )
    mbr[510:512] = b"\x55\xAA"

    type_guid = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
    disk_guid = uuid.uuid4().bytes_le

    num_entries = 128
    entry_size = 128
    entries = bytearray(num_entries * entry_size)
    for i, (name, slba, elba) in enumerate(partitions):
        uguid = uuid.uuid4().bytes_le
        nb = name.encode("utf-16le")
        e = bytearray(128)
        e[0:16] = type_guid
        e[16:32] = uguid
        struct.pack_into("<QQQ", e, 32, slba, elba, 0)
        e[56:56 + len(nb)] = nb
        entries[i * 128:(i + 1) * 128] = e

    entries_crc = zlib.crc32(entries) & 0xFFFFFFFF
    first_usable = 34
    last_usable = total_sectors - 34

    def make_hdr(cur_lba, bak_lba, part_lba):
        h = bytearray(92)
        struct.pack_into(
            "<8sIIIIQQQQ16sQIII",
            h, 0,
            b"EFI PART", 0x00010000, 92, 0, 0,
            cur_lba, bak_lba, first_usable, last_usable,
            disk_guid, part_lba, num_entries, entry_size, entries_crc,
        )
        crc = zlib.crc32(h) & 0xFFFFFFFF
        struct.pack_into("<I", h, 16, crc)
        return bytes(h) + b"\x00" * (512 - 92)

    pri_hdr = make_hdr(1, total_sectors - 1, 2)
    bak_hdr = make_hdr(total_sectors - 1, 1, total_sectors - 33)
    return bytes(mbr), pri_hdr, bytes(entries), bak_hdr


def main():
    print("Preparing output sysdir:", OUT_SYSDIR)
    os.makedirs(OUT_SYSDIR, exist_ok=True)
    for item in os.listdir(BASE_SYSDIR):
        if item in ("system.img", "VerifiedBootParams.textproto", "package.xml"):
            continue
        src = os.path.join(BASE_SYSDIR, item)
        dst = os.path.join(OUT_SYSDIR, item)
        if os.path.isdir(src):
            if os.path.exists(dst):
                shutil.rmtree(dst)
            shutil.copytree(src, dst)
        else:
            shutil.copy2(src, dst)

    base_sys_img = os.path.join(BASE_SYSDIR, "system.img")
    base_parts = extract_base_lp_partitions(base_sys_img)

    hyperos_size = os.path.getsize(HYPEROS_SYS)
    assert hyperos_size % SECTOR == 0, "HyperOS system.img size must be a multiple of 512 bytes"
    print(f"HyperOS 4 GSI system.img: {hyperos_size / 1024 / 1024:.2f} MiB")

    cur_sec = 2048
    part_specs = []

    sys_secs = hyperos_size // SECTOR
    part_specs.append(("system", cur_sec, sys_secs))
    cur_sec = align_up(cur_sec + sys_secs, ALIGN_SECTORS)

    dlkm_bytes = base_parts["system_dlkm"]
    dlkm_secs = len(dlkm_bytes) // SECTOR
    part_specs.append(("system_dlkm", cur_sec, dlkm_secs))
    cur_sec = align_up(cur_sec + dlkm_secs, ALIGN_SECTORS)

    custom_vendor = os.path.join(ROOT, "work/hyperos4_vendor.img")
    if os.path.exists(custom_vendor):
        vend_bytes = open(custom_vendor, "rb").read()
        print(f"Using patched HyperOS 4 vendor: {len(vend_bytes) / 1024 / 1024:.2f} MiB")
    else:
        vend_bytes = base_parts["vendor"]
    vend_secs = len(vend_bytes) // SECTOR
    part_specs.append(("vendor", cur_sec, vend_secs))
    cur_sec = align_up(cur_sec + vend_secs, ALIGN_SECTORS)

    super_sectors = align_up(cur_sec + 32 * 2048, ALIGN_SECTORS)
    super_size_bytes = super_sectors * SECTOR
    print(f"Total super size: {super_size_bytes / 1024 / 1024:.2f} MiB")

    geom_4k, meta_64k = build_lp_metadata(part_specs, super_size_bytes)
    vbmeta_bytes = make_disabled_vbmeta()
    vbmeta_digest = hashlib.sha256(vbmeta_bytes).hexdigest()

    vbmeta_start = 2048
    vbmeta_end = 4095
    super_start = 4096
    super_end = super_start + super_sectors - 1
    total_sectors = super_end + 1 + 2048

    mbr, pri_hdr, entries, bak_hdr = build_gpt_and_mbr(
        total_sectors,
        [("vbmeta", vbmeta_start, vbmeta_end), ("super", super_start, super_end)],
    )

    out_img = os.path.join(OUT_SYSDIR, "system.img")
    print(f"Writing GPT disk image to {out_img} ({total_sectors * SECTOR / 1024 / 1024:.2f} MiB)...")
    with open(out_img, "wb") as out:
        out.truncate(total_sectors * SECTOR)

        out.seek(0)
        out.write(mbr)
        out.write(pri_hdr)
        out.write(entries)

        out.seek(vbmeta_start * SECTOR)
        out.write(vbmeta_bytes)

        super_off = super_start * SECTOR
        out.seek(super_off + 4096)
        out.write(geom_4k)
        out.write(geom_4k)
        for _ in range(4):
            out.write(meta_64k)

        sys_start_off = super_off + part_specs[0][1] * SECTOR
        out.seek(sys_start_off)
        with open(HYPEROS_SYS, "rb") as src:
            while True:
                chunk = src.read(16 * 1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)

        out.seek(super_off + part_specs[1][1] * SECTOR)
        out.write(dlkm_bytes)
        out.seek(super_off + part_specs[2][1] * SECTOR)
        out.write(vend_bytes)

        out.seek((total_sectors - 33) * SECTOR)
        out.write(entries)
        out.seek((total_sectors - 1) * SECTOR)
        out.write(bak_hdr)

    vbp_path = os.path.join(OUT_SYSDIR, "VerifiedBootParams.textproto")
    with open(vbp_path, "w") as f:
        f.write(
            f"# androidboot.vbmeta.size={len(vbmeta_bytes)} androidboot.vbmeta.hash_alg=sha256 androidboot.vbmeta.digest={vbmeta_digest}\n"
            f"major_version: 2\n"
            f'param: "androidboot.vbmeta.size={len(vbmeta_bytes)}"\n'
            f'param: "androidboot.vbmeta.hash_alg=sha256"\n'
            f'param: "androidboot.vbmeta.digest={vbmeta_digest}"\n'
        )
    print("Done! VerifiedBootParams.textproto updated with disabled vbmeta digest:", vbmeta_digest)


if __name__ == "__main__":
    main()
