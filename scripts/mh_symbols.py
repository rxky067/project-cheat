#!/usr/bin/env python3
import os, re, struct, sys

KW = ("damage", "stamina", "health", "hitpoint", "maxhp", "attack",
      "defen", "critical", "energy", "skill", "vital", "recover",
      "consume", "player", "monster", "enemy", "weapon", "hurt",
      "injur", "invinc", "godmode", "buff", "debuff", "hp")

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_symbols.py /path/ke/MHMobile-IOS-Shipping [out.txt]")
        return 1
    path = sys.argv[1]
    outpath = sys.argv[2] if len(sys.argv) > 2 else "symbols.txt"
    with open(path, "rb") as f:
        hdr = f.read(0x100000)
        le = struct.unpack_from("<I", hdr, 0)[0]
        be = struct.unpack_from(">I", hdr, 0)[0]
        base = 0
        if le in (0xfeedfacf, 0xfeedface):
            endian = "<"
        elif be == 0xcafebabe:
            n = struct.unpack_from(">I", hdr, 4)[0]
            chosen = None
            for i in range(min(n, 32)):
                cpu, sub, off, sz, al = struct.unpack_from(">IIIII", hdr, 8 + i * 20)
                if chosen is None or cpu == 0x0100000c:
                    chosen = (cpu, off, sz)
            base = chosen[1]
            f.seek(base)
            hdr = f.read(0x100000)
            le = struct.unpack_from("<I", hdr, 0)[0]
            endian = "<"
        else:
            print("bukan Mach-O / fat yang dikenali")
            return 1

        magic = struct.unpack_from(endian + "I", hdr, 0)[0]
        is64 = magic == 0xfeedfacf
        ncmds = struct.unpack_from(endian + "I", hdr, 16)[0]
        sizeofcmds = struct.unpack_from(endian + "I", hdr, 20)[0]
        off = 32 if is64 else 28
        end = min(len(hdr), off + sizeofcmds)
        symtab = None
        libs = []
        while off + 8 <= end:
            cmd = struct.unpack_from(endian + "I", hdr, off)[0]
            cmdsize = struct.unpack_from(endian + "I", hdr, off + 4)[0]
            if cmdsize < 8 or off + cmdsize > end:
                break
            if cmd in (0xC, 0x18, 0x1F, 0x20, 0xD, 0x80000018, 0x8000001F, 0x80000020):
                no = struct.unpack_from(endian + "I", hdr, off + 8)[0]
                if 8 <= no < cmdsize:
                    lib = hdr[off+no:off+cmdsize].split(b"\0", 1)[0].decode("utf-8", "replace")
                    libs.append(lib)
            elif cmd == 0x2:
                symoff, nsyms, stroff, strsize = struct.unpack_from(endian + "IIII", hdr, off + 8)
                symtab = (symoff, nsyms, stroff, strsize)
            off += cmdsize

        print("custom dylibs:")
        for lib in libs:
            if not (lib.startswith("/usr/lib/") or lib.startswith("/System/Library/")):
                print(" ", lib)

        if not symtab:
            print("tidak ada LC_SYMTAB")
            return 1
        symoff, nsyms, stroff, strsize = symtab
        print("symtab: symoff=%#x nsyms=%d stroff=%#x strsize=%#x" %
              (symoff, nsyms, stroff, strsize))
        f.seek(base + stroff)
        strtab = f.read(strsize)
        f.seek(base + symoff)
        ent_size = 16 if is64 else 12
        raw = f.read(nsyms * ent_size)

    def get_name(idx):
        if idx <= 0 or idx >= len(strtab):
            return ""
        end = strtab.find(b"\0", idx)
        if end < 0:
            end = len(strtab)
        return strtab[idx:end].decode("utf-8", "replace")

    rows = []
    defined = 0
    undef = 0
    kw_re = re.compile("|".join(KW), re.I)
    kw_hits = []
    for i in range(nsyms):
        o = i * ent_size
        if o + ent_size > len(raw):
            break
        if is64:
            strx, ntype, sect, desc, value = struct.unpack_from(endian + "IBBHQ", raw, o)
        else:
            strx, ntype, sect, desc, value = struct.unpack_from(endian + "IBBHI", raw, o)
        name = get_name(strx)
        if not name:
            continue
        is_stab = (ntype & 0xe0) != 0
        typ = ntype & 0x0e
        ext = "E" if (ntype & 0x01) else " "
        if typ == 0:
            undef += 1
            kind = "U"
        else:
            defined += 1
            kind = "T" if typ == 0x0e else "D"
        if is_stab:
            kind = "S"
        rows.append("%016x %s%s %s" % (value, kind, ext, name))
        if kw_re.search(name) and len(kw_hits) < 250:
            kw_hits.append("%016x %s%s %s" % (value, kind, ext, name))

    with open(outpath, "w") as out:
        out.write("\n".join(rows))
        out.write("\n")
    print("defined=%d undef=%d total=%d" % (defined, undef, len(rows)))
    print("written:", outpath)
    print("keyword hits: %d" % len(kw_hits))
    for h in kw_hits:
        print("SYM:", h)
    print("sample:")
    for r in rows[:25]:
        print(" ", r)
    return 0

if __name__ == "__main__":
    sys.exit(main())
