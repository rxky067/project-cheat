#!/usr/bin/env python3
import struct, sys

# file offsets (within __TEXT, VA = 0x100000000 + offset)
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
        print("Pakai: python3 mh_ptr.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    offsets = []
    for a in sys.argv[2:]:
        offsets.append(int(a, 0))
    if not offsets:
        offsets = DEFAULT_OFFSETS
    pats = []
    for off in offsets:
        va = 0x100000000 + off
        pats.append((off, va, struct.pack("<Q", va)))
    results = {off: [] for off in offsets}
    chunk_size = 8 * 1024 * 1024
    pos = 0
    prev = b""
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            data = prev + chunk
            base = pos - len(prev)
            for off, va, pat in pats:
                start = 0
                while True:
                    i = data.find(pat, start)
                    if i < 0:
                        break
                    results[off].append(base + i)
                    start = i + 1
            prev = data[-7:]
            pos += len(chunk)
            print("\rscanned %d MB" % (pos // (1024 * 1024)), end="", flush=True)
    print("\n")
    for off in offsets:
        va = 0x100000000 + off
        hits = results[off]
        print("off=%#x va=%#x ptr_matches=%d" % (off, va, len(hits)))
        for h in hits[:30]:
            print("  ptr_file=%#x" % h)
    return 0

if __name__ == "__main__":
    sys.exit(main())
