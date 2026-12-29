#!/usr/bin/env python3
import re, struct, sys

ITEMS = [
    (0xbc20240, "name_table_entry_BlastDamage"),
    (0xbc202b0, "name_table_entry_ComputeDamageMultiplier"),
    (0xbc20910, "name_table_entry_TakeStaminaDamage"),
    (0xaa55d80, "LOG_TakeHealthDamage_Invincible"),
    (0xaa53cf8, "LOG_ABS_Invincible_validation_failed"),
    (0xaa53db0, "LOG_snapshot_invincible_Health"),
    (0xaa45b60, "LOG_ABS_Invincible_component_missing"),
    (0xaa45bce, "LOG_ABS_Invincible_nonfinite"),
    (0xaa1fb58, "LOG_ABS_Attr_NaN_Stamina"),
    (0xa9e0496, "NAME_TsUpdateUnlimitedStamina"),
    (0xa9e210a, "NAME_ArashiStaminaRateConfig"),
    (0xa8e8e78, "LOG_stub_StaminaRegeneration"),
    (0xa8e8f16, "LOG_stub_StaminaConsumption"),
    (0xa8e8fb2, "LOG_stub_StaminaMax"),
    (0xa7f433a, "NAME_InitializeStaminaRateConfig"),
    (0xa7fb612, "NAME_TakeStaminaDamage"),
    (0xa806760, "NAME_AssertInvincible"),
    (0xab40e50, "SCRIPT_GMComp_TogglePlayerPerceived"),
    (0xab40ea8, "SCRIPT_GMComp_CharacterUnlimitedHealth"),
    (0xab40f06, "SCRIPT_GMComp_Invincible"),
    (0xa664796, "TEXT_God_mode_on"),
    (0xa6647ae, "TEXT_God_Mode_off"),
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
