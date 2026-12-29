#!/usr/bin/env python3
import re, struct, sys

DEFAULT = [
    (0xa7f8106, "ComputeDamageMultiplier"),
    (0xa7f7f02, "ComputeCharacterEffectiveAttack"),
    (0xa7f83e4, "ComputeHealthPointLossValue"),
    (0xa7fb612, "TakeStaminaDamage"),
    (0xa7f433a, "InitializeStaminaRateConfig"),
    (0xa750322, "engine_log_invalid_actor"),
    (0xa7cddf6, "ReportStaminaAxisFromTs"),
    (0xab40ea8, "GMComp.CharacterUnlimitedHealth"),
]

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_refs.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    specs = DEFAULT
    if len(sys.argv) > 2:
        specs = []
        for a in sys.argv[2:]:
            off = int(a, 0)
            specs.append((off, "custom_%x" % off))
    pats4 = []
    pages = {}
    for off, label in specs:
        va = 0x100000000 + off
        pats4.append((off, label, va, struct.pack("<I", off)))
        pages.setdefault(va & ~0xfff, []).append((off, label, va, va & 0xfff))
    hits4 = {off: [] for off, _, _, _ in pats4}
    xrefs = {off: [] for off, _, _ in pats4}
    top_re = re.compile(b"[\x90\xb0\xd0\xf0]")
    chunk_size = 16 * 1024 * 1024
    pos = 0
    prev = b""
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            data = prev + chunk
            base = pos - len(prev)
            # 4-byte literal / low 32 bits of pointer / chained ptr
            for off, label, va, p4 in pats4:
                start = 0
                while True:
                    i = data.find(p4, start)
                    if i < 0:
                        break
                    foff = base + i
                    if foff >= 0 and len(hits4[off]) < 40:
                        hits4[off].append(foff)
                    start = i + 1
            # arm64 ADRP + ADD/LDR xrefs
            top = data[3::4]
            for m in top_re.finditer(top):
                i = m.start() * 4
                if i + 52 > len(data):
                    continue
                ins0 = struct.unpack_from("<I", data, i)[0]
                if (ins0 & 0x9F000000) != 0x90000000:
                    continue
                immlo = (ins0 >> 29) & 3
                immhi = (ins0 >> 5) & 0x7FFFF
                imm = (immhi << 2) | immlo
                if imm & 0x100000:
                    imm -= 0x200000
                rd = ins0 & 0x1F
                foff = base + i
                if foff < 0:
                    continue
                pc = 0x100000000 + foff
                page = (pc & ~0xfff) + (imm << 12)
                cands = pages.get(page)
                if not cands:
                    continue
                for off, label, va, lo12 in cands:
                    if lo12 != 0:
                        continue
                    if len(xrefs[off]) < 40:
                        xrefs[off].append(foff)
                for off, label, va, lo12 in cands:
                    for j in range(4, 52, 4):
                        ins = struct.unpack_from("<I", data, i + j)[0]
                        if (ins & 0xFF800000) == 0x91000000:
                            rn = (ins >> 5) & 0x1F
                            imm12 = (ins >> 10) & 0xFFF
                            if rn == rd and imm12 == lo12:
                                if len(xrefs[off]) < 40:
                                    xrefs[off].append(foff + j)
                                break
                        if (ins & 0xFFC00000) == 0xF9400000:
                            rn = (ins >> 5) & 0x1F
                            imm12 = (ins >> 10) & 0xFFF
                            if rn == rd and (imm12 * 8) == lo12:
                                if len(xrefs[off]) < 40:
                                    xrefs[off].append(foff + j)
                                break
            prev = data[-52:]
            pos += len(chunk)
            print("\rscanned %d MB" % (pos // (1024 * 1024)), end="", flush=True)
    print("\n")
    for off, label in specs:
        va = 0x100000000 + off
        print("=== %s off=%#x va=%#x ===" % (label, off, va))
        h4 = hits4[off]
        print("  4byte_matches=%d" % len(h4))
        for h in h4[:12]:
            print("    at_file=%#x" % h)
        xr = sorted(set(xrefs[off]))
        print("  arm64_xrefs=%d" % len(xr))
        for h in xr[:12]:
            print("    code_file=%#x code_va=%#x" % (h, 0x100000000 + h))
    return 0

if __name__ == "__main__":
    sys.exit(main())
