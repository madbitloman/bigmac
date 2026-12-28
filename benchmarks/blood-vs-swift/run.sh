#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BENCH="$ROOT/benchmarks/blood-vs-swift"
FIX="/tmp/bigmac-bench-fixtures"
BLOOD_BIN="${BLOOD_BIN:-$HOME/.blood/bin/blood}"
ITERS="${1:-5}"

rm -rf "$FIX"
mkdir -p "$FIX/dupes/sub1" "$FIX/dupes/sub2" "$FIX/dupes/sub3"

echo "==> Generating deterministic benchmark fixtures in $FIX"
# 1. Hosts list: real 78k+ list from BigMac
HOSTS_FILE="$ROOT/Resources/hosts-blocklist.txt"

# 2. Synthetic 15,000-socket lsof -F pcnPT output
python3 - <<'PY' > "$FIX/lsof.txt"
for p in range(1, 301):
    print(f"p{1000 + p}")
    print(f"cAppWorker{p % 40}")
    for fd in range(1, 51):
        print(f"f{fd}")
        proto = "TCP" if fd % 5 != 0 else "UDP"
        print(f"P{proto}")
        if fd % 10 == 0:
            print(f"n*:{8000 + fd}")
            print("TST=LISTEN")
        elif fd % 7 == 0:
            print(f"n127.0.0.1:{40000+fd}->127.0.0.1:{9000+fd}")
            print("TST=ESTABLISHED")
        elif fd % 3 == 0:
            print(f"n[fe80::1]:{50000+fd}->[2001:db8::{p}]:443")
            print("TST=ESTABLISHED")
        else:
            print(f"n192.168.1.20:{50000+fd}->198.51.100.{(p + fd) % 250}:{443 if fd % 2 == 0 else 8443}")
            print("TST=ESTABLISHED")
PY

# 3. Duplicate finder tree: ~64 MB across 160 files (duplicates, near-duplicates, hardlinks, uniques)
python3 - <<'PY'
import os, random
random.seed(42)
base = "/tmp/bigmac-bench-fixtures/dupes"
dirs = [f"{base}/sub1", f"{base}/sub2", f"{base}/sub3"]
# 20 duplicate groups of 512 KB (3 copies each = 60 files, ~30 MB) + 1 near-dupe per group (20 files)
for g in range(20):
    blob = bytearray(random.getrandbits(8) for _ in range(512 * 1024))
    for c in range(3):
        p = f"{dirs[c]}/dup_{g:02d}_{c}.bin"
        with open(p, "wb") as f:
            f.write(blob)
    # hardlink copy (must collapse)
    os.link(f"{dirs[0]}/dup_{g:02d}_0.bin", f"{dirs[0]}/dup_{g:02d}_hardlink.bin")
    # near-duplicate (same first/mid/last 64KB? mutate byte at 96KB so it hits full-hash!)
    near = bytearray(blob)
    near[96 * 1024] ^= 0xFF
    with open(f"{dirs[1]}/near_{g:02d}.bin", "wb") as f:
        f.write(near)
# 60 unique files of varying sizes (100 KB .. 400 KB)
for u in range(60):
    sz = (100 + (u % 10) * 30) * 1024
    with open(f"{dirs[u % 3]}/uniq_{u:02d}.bin", "wb") as f:
        f.write(os.urandom(sz))
PY

echo "==> Building Swift release binary (swiftc -O)"
T0=$(python3 -c 'import time; print(time.monotonic())')
swiftc -O "$BENCH/swift/main.swift" -o "$FIX/swift_bench"
T1=$(python3 -c 'import time; print(time.monotonic())')
SWIFT_BUILD=$(python3 -c "print(f'{$T1 - $T0:.2f}')")
SWIFT_SIZE=$(stat -f%z "$FIX/swift_bench")

echo "==> Building Blood release binary (blood build)"
T0=$(python3 -c 'import time; print(time.monotonic())')
(cd "$BENCH/blood" && "$BLOOD_BIN" build -o "$FIX/blood_bench")
T1=$(python3 -c 'import time; print(time.monotonic())')
BLOOD_BUILD=$(python3 -c "print(f'{$T1 - $T0:.2f}')")
BLOOD_SIZE=$(stat -f%z "$FIX/blood_bench")

echo "==> Running Swift ($ITERS iterations)"
/usr/bin/time -l "$FIX/swift_bench" "$HOSTS_FILE" "$FIX/lsof.txt" "$FIX/dupes" "$ITERS" 2> "$FIX/swift_time.txt" | tee "$FIX/swift_out.txt"

echo "==> Running Blood ($ITERS iterations)"
/usr/bin/time -l "$FIX/blood_bench" "$HOSTS_FILE" "$FIX/lsof.txt" "$FIX/dupes" "$ITERS" 2> "$FIX/blood_time.txt" | tee "$FIX/blood_out.txt"

SWIFT_RSS=$(awk '/maximum resident set size/ {print $1}' "$FIX/swift_time.txt")
BLOOD_RSS=$(awk '/maximum resident set size/ {print $1}' "$FIX/blood_time.txt")
echo "meta|swift|build_s=$SWIFT_BUILD|bin_bytes=$SWIFT_SIZE|rss_bytes=$SWIFT_RSS"
echo "meta|blood|build_s=$BLOOD_BUILD|bin_bytes=$BLOOD_SIZE|rss_bytes=$BLOOD_RSS"
