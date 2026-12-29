#!/usr/bin/env python3
import re, struct, sys

ITEMS = [
    (0xaa55e3e, "STR_CurStamina"),
    (0xaa55e54, "STR_next_after_CurStamina"),
    (0xaa1f574, "STR_Stamina"),
    (0xaa1fbde, "STR_Modifier_Stamina"),
    (0xaa50140, "STR_stamina_lower"),
    (0xaa4eddc, "STR_PetStamina"),
    (0xa9f8400, "STR_GetStaminaRegeneration"),
    (0xa9e854c, "STR_ABSStaminaTsAxes"),
    (0xa9e856e, "STR_ABSStaminaRecordFields"),
    (0xa9e210a, "STR_ArashiStaminaRateConfig"),
    (0xa9e0496, "STR_TsUpdateUnlimitedStamina"),
    (0xaa46450, "STR_SwimStaminaCurveZero"),
    (0xaa46524, "STR_GlideConsumeStaminaOverride"),
    (0xaa466ea, "STR_TempCurve_SwimStamina"),
    (0xaa86664, "STR_mh_WorldUI_Stamina"),
    (0xaa8668a, "STR_Shared_stamina_anchor_migration"),
]

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_game_refs.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    specs = list(ITEMS)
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
    xrefs = {off: [] for off, _ in specs}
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
            for off, label, va, p4 in pats4:
                start = 0
                while True:
                    i = data.find(p4, start)
                    if i < 0:
                        break
                    foff = base + i
                    if foff >= 0 and len(hits4[off]) < 30:
                        hits4[off].append(foff)
                    start = i + 1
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
                    if lo12 == 0 and len(xrefs[off]) < 30:
                        xrefs[off].append(foff)
                    for j in range(4, 52, 4):
                        ins = struct.unpack_from("<I", data, i + j)[0]
                        if (ins & 0xFF800000) == 0x91000000:
                            rn = (ins >> 5) & 0x1F
                            imm12 = (ins >> 10) & 0xFFF
                            if rn == rd and imm12 == lo12:
                                if len(xrefs[off]) < 30:
                                    xrefs[off].append(foff + j)
                                break
                        if (ins & 0xFFC00000) == 0xF9400000:
                            rn = (ins >> 5) & 0x1F
                            imm12 = (ins >> 10) & 0xFFF
                            if rn == rd and (imm12 * 8) == lo12:
                                if len(xrefs[off]) < 30:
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
        for h in h4[:8]:
            print("    data_file=%#x data_va=%#x" % (h, 0x100000000 + h))
        xr = sorted(set(xrefs[off]))
        print("  arm64_xrefs=%d" % len(xr))
        for h in xr[:8]:
            print("    code_file=%#x code_va=%#x" % (h, 0x100000000 + h))
    return 0

if __name__ == "__main__":
    sys.exit(main())
