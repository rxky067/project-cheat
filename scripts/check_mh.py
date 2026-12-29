#!/usr/bin/env python3
import os, re, struct, sys

KEYWORDS = ("damage", "stamina", "health", "hitpoint", "maxhp",
            "attack", "defense", "critical", "energy", "skill")
MARKERS = (b"UnityFramework", b"GameAssembly", b"global-metadata.dat",
           b"il2cpp", b"UnityEngine", b"Unreal", b"UE4", b"PakFile",
           b"Blueprint", b"anogs")

def u32(b, o, endian):
    return struct.unpack_from(endian + "I", b, o)[0]

def parse_slice(f, base, size, endian):
    f.seek(base)
    hdr = f.read(min(0x4000, size))
    magic = u32(hdr, 0, endian)
    if magic not in (0xfeedface, 0xfeedfacf):
        print("  slice bukan Mach-O valid, magic=%#x" % magic)
        return None
    is64 = magic == 0xfeedfacf
    cpu = u32(hdr, 4, endian)
    filetype = u32(hdr, 12, endian)
    ncmds = u32(hdr, 16, endian)
    sizeofcmds = u32(hdr, 20, endian)
    print("  cpu=%#x filetype=%d 64bit=%s ncmds=%d" % (cpu, filetype, is64, ncmds))
    off = 32 if is64 else 28
    end = min(len(hdr), off + sizeofcmds)
    crypt = None
    libs = []
    nsyms = None
    while off + 8 <= end:
        cmd = u32(hdr, off, endian)
        cmdsize = u32(hdr, off + 4, endian)
        if cmdsize < 8 or off + cmdsize > end:
            print("    load command rusak di %#x" % off)
            break
        if cmd == 0x19 and is64:
            segname = hdr[off+8:off+24].split(b"\0", 1)[0].decode("ascii", "replace")
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from(endian + "QQQQ", hdr, off+24)
            if segname in ("__TEXT", "__DATA", "__DATA_CONST", "__LINKEDIT"):
                print("    seg %-14s vm=%#x vmsize=%#x fileoff=%#x filesize=%#x" %
                      (segname, vmaddr, vmsize, fileoff, filesize))
        elif cmd in (0xC, 0x18, 0x1F, 0x20, 0xD, 0x80000018, 0x8000001F, 0x80000020):
            name_off = u32(hdr, off+8, endian)
            if 8 <= name_off < cmdsize:
                lib = hdr[off+name_off:off+cmdsize].split(b"\0", 1)[0].decode("utf-8", "replace")
                libs.append(lib)
        elif cmd in (0x2C, 0x21):
            if cmdsize >= 20:
                cryptoff, cryptsize, cryptid = struct.unpack_from(endian + "III", hdr, off+8)
                crypt = (cryptoff, cryptsize, cryptid)
        elif cmd == 0x2:
            symoff, nsyms_v, stroff, strsize = struct.unpack_from(endian + "IIII", hdr, off+8)
            nsyms = nsyms_v
        off += cmdsize
    if crypt:
        cryptoff, cryptsize, cryptid = crypt
        print("    encryption: off=%#x size=%#x cryptid=%d -> %s" %
              (cryptoff, cryptsize, cryptid,
               "DECRYPTED" if cryptid == 0 else "MASIH TERENKRIPSI"))
    else:
        print("    encryption: tidak ada LC_ENCRYPTION_INFO (anggap tidak terenkripsi)")
    if nsyms is not None:
        print("    symtab nsyms=%d" % nsyms)
    if libs:
        print("    dylibs (%d):" % len(libs))
        for lib in libs[:40]:
            print("      ", lib)
        if len(libs) > 40:
            print("      ...")
    return is64

def scan_strings(f, base, size):
    found_markers = set()
    hits = set()
    pat = re.compile(rb"[ -~]{8,}")
    chunk_size = 4 * 1024 * 1024
    done = 0
    f.seek(base)
    while done < size:
        chunk = f.read(min(chunk_size, size - done))
        if not chunk:
            break
        done += len(chunk)
        for m in MARKERS:
            if m in chunk:
                found_markers.add(m.decode("ascii", "replace"))
        for m in pat.finditer(chunk):
            s = m.group()
            low = s.lower()
            if any(k.encode() in low for k in KEYWORDS):
                if len(hits) < 120:
                    hits.add(s[:200].decode("ascii", "replace"))
    return found_markers, hits

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 check_mh.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    size = os.path.getsize(path)
    print("file:", path)
    print("size:", size, "bytes", "(%.1f MB)" % (size / 1048576.0))
    with open(path, "rb") as f:
        hdr = f.read(0x4000)
        raw = hdr[:4]
        le = struct.unpack_from("<I", hdr, 0)[0]
        be = struct.unpack_from(">I", hdr, 0)[0]
        print("magic bytes:", raw.hex())
        if le in (0xfeedfacf, 0xfeedface):
            print("format: thin Mach-O (little-endian)")
            parse_slice(f, 0, size, "<")
            scan_base, scan_size = 0, size
        elif be == 0xcafebabe:
            n = struct.unpack_from(">I", hdr, 4)[0]
            print("format: fat Mach-O, arch count=%d" % n)
            chosen = None
            if n > 32:
                print("  jumlah arch tidak wajar")
                return 1
            for i in range(n):
                cpu, sub, off, ssize, align = struct.unpack_from(">IIIII", hdr, 8 + i * 20)
                print("  arch[%d] cpu=%#x off=%#x size=%#x" % (i, cpu, off, ssize))
                if chosen is None or cpu == 0x0100000c:
                    chosen = (cpu, off, ssize)
            if chosen:
                print("  memilih slice cpu=%#x off=%#x size=%#x" % chosen)
                parse_slice(f, chosen[1], chosen[2], "<")
                scan_base, scan_size = chosen[1], chosen[2]
            else:
                scan_base, scan_size = 0, size
        else:
            print("format: BUKAN Mach-O yang dikenali")
            return 1
        markers, hits = scan_strings(f, scan_base, scan_size)
        print("engine markers:", ", ".join(sorted(markers)) if markers else "(tidak ada)")
        print("keyword strings: %d" % len(hits))
        for s in sorted(hits):
            print("STR:", s)
    return 0

if __name__ == "__main__":
    sys.exit(main())
