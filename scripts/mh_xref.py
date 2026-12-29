#!/usr/bin/env python3
import re, struct, sys

DEFAULT_OFFSETS = [
    0xa7f8106,  # ComputeDamageMultiplier
    0xa7f7f02,  # ComputeCharacterEffectiveAttack
    0xa7f83e4,  # ComputeHealthPointLossValue
    0xa7fb612,  # TakeStaminaDamage
    0xa7f433a,  # InitializeStaminaRateConfig
    0xa8e8fb2,  # StaminaMax stub
    0xab40ea8,  # GMComp.CharacterUnlimitedHealth
]

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_xref.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    offs = [int(a, 0) for a in sys.argv[2:]] or DEFAULT_OFFSETS
    targets = {}
    for off in offs:
        va = 0x100000000 + off
        targets[off] = (va, va & ~0xfff)
    hits = {off: [] for off in offs}
    chunk_size = 16 * 1024 * 1024
    pos = 0
    prev = b""
    top_re = re.compile(b"[\x90\xb0\xd0\xf0]")
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            data = prev + chunk
            base = pos - len(prev)
            top = data[3::4]
            for m in top_re.finditer(top):
                i = m.start() * 4
                if i + 16 > len(data):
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
                for off, (va, vpage) in targets.items():
                    if page != vpage:
                        continue
                    lo12 = va & 0xfff
                    for j in (4, 8, 12):
                        ins = struct.unpack_from("<I", data, i + j)[0]
                        # ADD (immediate), 64-bit: 0x91000000 mask
                        if (ins & 0xFF800000) == 0x91000000:
                            rn = (ins >> 5) & 0x1F
                            imm12 = (ins >> 10) & 0xFFF
                            if rn == rd and imm12 == lo12:
                                hits[off].append((foff + j, pc + j, rd))
                        # LDR (unsigned immediate), 64-bit: 0xF9400000
                        if (ins & 0xFFC00000) == 0xF9400000:
                            rn = (ins >> 5) & 0x1F
                            imm12 = (ins >> 10) & 0xFFF
                            if rn == rd and (imm12 * 8) == lo12:
                                hits[off].append((foff + j, pc + j, rd))
            prev = data[-16:]
            pos += len(chunk)
            print("\rscanned %d MB" % (pos // (1024 * 1024)), end="", flush=True)
    print("\n")
    for off in offs:
        va = 0x100000000 + off
        hs = hits[off]
        print("off=%#x va=%#x xrefs=%d" % (off, va, len(hs)))
        seen = set()
        for foff, iva, rd in hs:
            if foff in seen:
                continue
            seen.add(foff)
            print("  code_file=%#x code_va=%#x" % (foff, iva))
    return 0

if __name__ == "__main__":
    sys.exit(main())
