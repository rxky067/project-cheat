#!/usr/bin/env python3
import os, struct, sys

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_quick.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    size = os.path.getsize(path)
    print("file:", path)
    print("size:", size, "(%.1f MB)" % (size / 1048576.0))
    with open(path, "rb") as f:
        hdr = f.read(0x100000)
    raw = hdr[:4]
    le = struct.unpack_from("<I", hdr, 0)[0]
    be = struct.unpack_from(">I", hdr, 0)[0]
    print("magic:", raw.hex())
    base = 0
    if le in (0xfeedfacf, 0xfeedface):
        endian = "<"
    elif be == 0xcafebabe:
        n = struct.unpack_from(">I", hdr, 4)[0]
        print("fat Mach-O archs:", n)
        chosen = None
        for i in range(min(n, 16)):
            cpu, sub, off, sz, al = struct.unpack_from(">IIIII", hdr, 8 + i * 20)
            print("  arch cpu=%#x off=%#x size=%#x" % (cpu, off, sz))
            if chosen is None or cpu == 0x0100000c:
                chosen = (cpu, off, sz)
        if not chosen:
            print("no slice")
            return 1
        base = chosen[1]
        with open(path, "rb") as f:
            f.seek(base)
            hdr = f.read(0x100000)
        le = struct.unpack_from("<I", hdr, 0)[0]
        endian = "<"
    else:
        print("bukan Mach-O yang dikenali")
        return 1

    magic = struct.unpack_from(endian + "I", hdr, 0)[0]
    is64 = magic == 0xfeedfacf
    cpu = struct.unpack_from(endian + "I", hdr, 4)[0]
    ft = struct.unpack_from(endian + "I", hdr, 12)[0]
    ncmds = struct.unpack_from(endian + "I", hdr, 16)[0]
    sizeofcmds = struct.unpack_from(endian + "I", hdr, 20)[0]
    print("cpu=%#x filetype=%d 64bit=%s ncmds=%d cmds=%d" %
          (cpu, ft, is64, ncmds, sizeofcmds))
    off = 32 if is64 else 28
    end = min(len(hdr), off + sizeofcmds)
    libs = []
    syms = None
    while off + 8 <= end:
        cmd = struct.unpack_from(endian + "I", hdr, off)[0]
        cmdsize = struct.unpack_from(endian + "I", hdr, off + 4)[0]
        if cmdsize < 8 or off + cmdsize > end:
            print("load command rusak di %#x" % off)
            break
        if cmd == 0x19 and is64:
            seg = hdr[off+8:off+24].split(b"\0", 1)[0].decode("ascii", "replace")
            vm, vms, fo, fs = struct.unpack_from(endian + "QQQQ", hdr, off+24)
            if seg in ("__TEXT", "__DATA", "__DATA_CONST", "__LINKEDIT"):
                print("  seg %-13s vm=%#x size=%#x file=%#x" % (seg, vm, vms, fs))
        elif cmd in (0xC, 0x18, 0x1F, 0x20, 0xD, 0x80000018, 0x8000001F, 0x80000020):
            no = struct.unpack_from(endian + "I", hdr, off + 8)[0]
            if 8 <= no < cmdsize:
                lib = hdr[off+no:off+cmdsize].split(b"\0", 1)[0].decode("utf-8", "replace")
                libs.append(lib)
        elif cmd in (0x2C, 0x21) and cmdsize >= 20:
            co, cs, ci = struct.unpack_from(endian + "III", hdr, off + 8)
            print("  encryption: cryptid=%d -> %s" %
                  (ci, "DECRYPTED" if ci == 0 else "MASIH TERENKRIPSI"))
        elif cmd == 0x2:
            syms = struct.unpack_from(endian + "I", hdr, off + 12)[0]
        off += cmdsize
    if syms is not None:
        print("  symtab nsyms=%d" % syms)
    print("dylibs:", len(libs))
    for lib in libs[:40]:
        print(" ", lib)
    markers = (b"UnityFramework", b"GameAssembly", b"global-metadata",
               b"il2cpp", b"UnityEngine", b"Unreal", b"UE4", b"PakFile",
               b"Blueprint", b"anogs")
    head = hdr.lower()
    found = [m.decode() for m in markers if m.lower() in head]
    print("markers (header/first 1MB):", found if found else "(tidak ada)")
    return 0

if __name__ == "__main__":
    sys.exit(main())
