#!/usr/bin/env python3
import re, sys

KW = ("damage", "stamina", "health", "hit", "attack", "defen", "attribute",
      "attr", "buff", "consume", "recover", "invincible", "god", "hurt",
      "injur", "vital", "energy", "skill", "player", "monster", "enemy",
      "weapon", "calc", "modify", "setcur", "getcur", "shield", "poison",
      "fatigue", "exhaust", "timer", "cooldown")

PRINT_KW = ("stamina", "damage", "health", "attack", "attribute", "invincible")

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_names.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    outpath = sys.argv[2] if len(sys.argv) > 2 else "/root/mho116/names.txt"
    pat = re.compile(rb"(?:[ -~]\x00){4,}")
    seen = set()
    rows = []
    counts = {}
    chunk_size = 16 * 1024 * 1024
    overlap = 512
    pos = 0
    tail = b""
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            data = tail + chunk
            base = pos - len(tail)
            for m in pat.finditer(data):
                raw = m.group()
                try:
                    s = raw.decode("utf-16le", "ignore")
                except Exception:
                    continue
                low = s.lower()
                hit = [k for k in KW if k in low]
                if not hit:
                    continue
                if s in seen:
                    continue
                seen.add(s)
                rows.append((base + m.start(), s))
                for k in hit:
                    counts[k] = counts.get(k, 0) + 1
            tail = data[-overlap:]
            pos += len(chunk)
            print("\rscanned %d MB, names=%d" % (pos // (1024 * 1024), len(rows)),
                  end="", flush=True)
    print("\n")
    with open(outpath, "w") as out:
        for off, s in rows:
            out.write("U %08x %s\n" % (off, s))
    print("written:", outpath, "total:", len(rows))
    print("counts:")
    for k in sorted(counts):
        print("  %s=%d" % (k, counts[k]))
    print("core samples:")
    shown = 0
    for off, s in rows:
        low = s.lower()
        if any(k in low for k in PRINT_KW):
            print("  U %08x %s" % (off, s[:180]))
            shown += 1
            if shown >= 120:
                break
    return 0

if __name__ == "__main__":
    sys.exit(main())
