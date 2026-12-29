#!/usr/bin/env python3
import sys

KEYS = [b"Damage", b"Stamina", b"Health", b"Attack", b"Defense",
        b"Critical", b"Vital", b"Recover", b"Consume", b"Monster",
        b"Enemy", b"Player", b"Weapon", b"Buff", b"Skill", b"Hurt"]

def clean_ascii(b):
    return "".join(chr(c) if 32 <= c < 127 else "." for c in b)

def ascii_ctx(data, i, klen):
    a = max(0, i - 60)
    b = min(len(data), i + klen + 90)
    return clean_ascii(data[a:b])

def utf16_ctx(data, i, klen):
    a = max(0, i - 80)
    a -= (a % 2)
    b = min(len(data), i + klen + 120)
    if b % 2:
        b -= 1
    try:
        s = data[a:b].decode("utf-16le", "replace")
    except Exception:
        s = ""
    s = "".join(ch if (ch.isprintable() and ch not in "\r\n\t") else "." for ch in s)
    return s

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_kwscan.py /path/ke/MHMobile-IOS-Shipping")
        return 1
    path = sys.argv[1]
    keys_a = [(k, k.lower()) for k in KEYS]
    keys_u = [(k, k.decode("ascii").lower().encode("utf-16le")) for k in KEYS]
    counts = {k: 0 for k in KEYS}
    hits_a = {k: [] for k in KEYS}
    hits_u = {k: [] for k in KEYS}
    chunk_size = 8 * 1024 * 1024
    overlap = 256
    pos = 0
    tail = b""
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            data = tail + chunk
            base = pos - len(tail)
            low = data.lower()
            for orig, lowkey in keys_a:
                start = 0
                while True:
                    i = low.find(lowkey, start)
                    if i < 0:
                        break
                    counts[orig] += 1
                    if len(hits_a[orig]) < 12:
                        ctx = ascii_ctx(data, i, len(lowkey))
                        hits_a[orig].append((base + i, ctx))
                    start = i + len(lowkey)
            for orig, ukey in keys_u:
                start = 0
                while True:
                    i = low.find(ukey, start)
                    if i < 0:
                        break
                    counts[orig] += 1
                    if len(hits_u[orig]) < 12:
                        ctx = utf16_ctx(data, i, len(ukey))
                        hits_u[orig].append((base + i, ctx))
                    start = i + len(ukey)
            tail = data[-overlap:]
            pos += len(chunk)
            print("\rscanned %d MB" % (pos // (1024 * 1024)), end="", flush=True)
    print("\n")
    for orig in KEYS:
        print("=== %s: ascii=%d utf16=%d ===" %
              (orig.decode(), len(hits_a[orig]), len(hits_u[orig])))
        for off, ctx in hits_a[orig]:
            print("  A %#x | %s" % (off, ctx))
        for off, ctx in hits_u[orig]:
            print("  U %#x | %s" % (off, ctx))
    return 0

if __name__ == "__main__":
    sys.exit(main())
