#!/usr/bin/env bash
# Build a new spk release from source for the SmechOS triple and package it as
# spk.spkg, using spk-compile.py's own phases (never a prebuilt binary).
#
#   env: SPK_REF   commit or tag of Smech-Labs/spk to build (default: its newest tag,
#                  or the ref already pinned in spk-compile.py if there are no tags)
#        SPK_VER   version string for that ref (default: the tag without a leading v)
#        PROFILE   spk-compile profile whose build root holds libsolv (default smechos-plasma-live)
#        OUT_DIR   where spk.spkg and spk.version are written (default ./spk-out)
#
# This needs the builder environment (the Ubuntu 24.04 build image with the
# SmechOS cross toolchain, Rust and a libsolv build in the target), not a plain
# runner.  It fails early and says so if that is missing.
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${PROFILE:-smechos-plasma-live}"
OUT_DIR="${OUT_DIR:-spk-out}"; mkdir -p "$OUT_DIR"

[ -e /etc/smechos-build-image ] || { echo "not inside the SmechOS build image (/etc/smechos-build-image missing): run this job on the spk-builder runner"; exit 2; }
for t in rustc cargo python3 tar gh; do command -v "$t" >/dev/null || { echo "missing tool: $t"; exit 2; }; done

ref="${SPK_REF:-}"; ver="${SPK_VER:-}"
if [ -z "$ref" ]; then
  tag=$(gh api repos/Smech-Labs/spk/tags -q '.[0].name' 2>/dev/null || true)
  if [ -n "$tag" ]; then ref="$tag"; ver="${ver:-${tag#v}}"; fi
fi
if [ -n "$ref" ]; then
  sha=$(gh api "repos/Smech-Labs/spk/commits/$ref" -q .sha)
  [ -n "$ver" ] || { echo "SPK_VER is required when SPK_REF is a commit"; exit 2; }
  echo "building spk $ver from Smech-Labs/spk@$sha"
  # Point the local spk-compile.py at this release (the only two lines phase_spk reads).
  python3 - "$ver" "$sha" <<'PY'
import re, sys
ver, sha = sys.argv[1:3]
p = "spk-compile.py"
s = open(p, encoding="utf-8").read()
i = s.index("def phase_spk(target):")
j = s.index("\ndef ", i + 1)
body = s[i:j]
body, n1 = re.subn(r'(\n    ver = ")[^"]+(")', r'\g<1>' + ver + r'\2', body, count=1)
body, n2 = re.subn(r'(\n    source_ref = ")[0-9a-f]{40}(")', r'\g<1>' + sha + r'\2', body, count=1)
assert n1 == 1 and n2 == 1, "phase_spk layout changed; update scripts/build-spk.sh"
open(p, "w", encoding="utf-8", newline="\n").write(s[:i] + body + s[j:])
PY
else
  ver=$(sed -n '/^def phase_spk/,/^def /{s/^    ver = "\(.*\)"/\1/p}' spk-compile.py | head -1)
  echo "no tag found; building the ref already pinned in spk-compile.py (spk $ver)"
fi

# phase_spk rebuilds the SmechOS std with the host rustc (-Zbuild-std) from the
# Rust library sources that the long `rust` phase normally leaves in
# BUILD_TMP/rust-src.  Fetch exactly that release's source tarball (checksum
# verified) instead of running the multi-hour rust phase.
RV=$(sed -n 's/^    rv  = "\(.*\)"/\1/p' spk-compile.py | head -1)
RS=/mnt/smechos_build_tmp/rust-src
if [ ! -d "$RS/library" ]; then
  tarball=/mnt/spk-compile-sources/rustc-$RV-src.tar.xz; mkdir -p /mnt/spk-compile-sources "$RS"
  curl -fsSL -o "$tarball" "https://static.rust-lang.org/dist/rustc-$RV-src.tar.xz"
  curl -fsSL -o "$tarball.sha256" "https://static.rust-lang.org/dist/rustc-$RV-src.tar.xz.sha256"
  [ "$(sha256sum "$tarball" | cut -d' ' -f1)" = "$(cut -d' ' -f1 "$tarball.sha256")" ] || { echo "rustc source checksum mismatch"; exit 1; }
  tar --strip-components=1 -xf "$tarball" -C "$RS"
fi

# libsolv links zlib/zstd/xz/expat.  userland-glibc builds the base userland
# (including xz/liblzma) into the target root; cross-deps builds zlib, zstd,
# expat and the rest of the library chain.  The root and the phase stamps live
# on the builder's persistent volumes.  `--phase X` re-runs a phase even when it
# is stamped, so check the stamp here: a fresh builder pays for these phases
# once (about an hour), later runs go straight to spk.  FORCE_PHASES=1 rebuilds.
STAMPS=/mnt/spk-compile-sources/.stamps
run_phase() {
  local n="$1"
  if [ -e "$STAMPS/${PROFILE}-$n.done" ] && [ -z "${FORCE_PHASES:-}" ]; then
    echo "phase $n already built (stamp present), skipping"
  else
    python3 spk-compile.py "$PROFILE" --phase "$n"
  fi
}
run_phase userland-glibc
run_phase cross-deps
run_phase libsolv
python3 spk-compile.py "$PROFILE" --phase spk
SPKG_ONLY=spk python3 spk-compile.py "$PROFILE" --phase bundle-spkg

pkg=/mnt/smechos-packages-spkg/spk.spkg
[ -f "$pkg" ] || { echo "bundle-spkg did not produce $pkg"; exit 1; }
got=$(tar -xOf "$pkg" control.tar.xz | tar -xJOf - ./control | sed -n 's/^version: //p')
[ "$got" = "$ver" ] || { echo "package says version '$got', expected '$ver'"; exit 1; }
cp "$pkg" "$OUT_DIR/spk.spkg"; echo "$ver" > "$OUT_DIR/spk.version"
sha256sum "$OUT_DIR/spk.spkg" | tee "$OUT_DIR/spk.spkg.sha256"
echo "built spk $ver"
