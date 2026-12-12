#!/usr/bin/env bash
# Package the SPU bench as a minimal PSL1GHT homebrew app.
#
# RPCS3 refused to boot the bench's .self directly (process aborted before
# main, no tty output). The game boots fine as a packaged app, so this mirrors
# tools/package_pkg.sh from the game repo: EBOOT.BIN (NPDRM, drmType 3) plus a
# PARAM.SFO, staged as a folder and wrapped into an installable .pkg.
#
#   ./package.sh [output-directory]
#
# Environment overrides: PS3DEV, CONTENT_ID, TITLE_ID, TITLE, APP_VER.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
OUT_DIR="${1:-$ROOT/build/spu_bench_pkg}"
STAGE="${BENCH_STAGE:-$ROOT/build/spu_bench_stage}"

CONTENT_ID="${CONTENT_ID:-UP0001-SPUBENCH_00-0000000000000000}"
TITLE_ID="${TITLE_ID:-SPUBENCH0}"
TITLE="${TITLE:-SDV SPU MP3 Bench}"
APP_VER="${APP_VER:-01.00}"

die() { echo "package: $*" >&2; exit 1; }

if [[ -z "${PS3DEV:-}" ]]; then
  for candidate in "$ROOT/../sources/ps3dev" "$ROOT/../../sources/ps3dev"; do
    if [[ -x "$candidate/ppu/bin/powerpc64-ps3-elf-gcc" ]]; then
      PS3DEV="$candidate"; break
    fi
  done
fi
[[ -n "${PS3DEV:-}" ]] || die "no PS3 toolchain found; export PS3DEV"

PKG="$PS3DEV/bin/pkg"
SFO="$PS3DEV/bin/sfo"
MAKE_NPDRM="$PS3DEV/bin/make_self_npdrm"
ICON="${ICON0:-$PS3DEV/bin/ICON0.PNG}"
for tool in "$PKG" "$SFO" "$MAKE_NPDRM"; do
  [[ -x "$tool" ]] || die "missing toolchain binary: $tool"
done

ELF="${BENCH_ELF:-$HERE/spu_bench.elf}"
[[ -f "$ELF" ]] || die "missing $ELF; run make in $HERE first"

mkdir -p "$OUT_DIR"
rm -rf "$STAGE"
mkdir -p "$STAGE/USRDIR"

"$MAKE_NPDRM" "$ELF" "$STAGE/USRDIR/EBOOT.BIN" "$CONTENT_ID" >/dev/null

SFO_XML="$(mktemp)"
trap 'rm -f "$SFO_XML"' EXIT
cat > "$SFO_XML" <<EOF
<?xml version="1.0" ?>
<sfo>
  <value name="APP_VER" type="string">$APP_VER</value>
  <value name="ATTRIBUTE" type="integer">0</value>
  <value name="BOOTABLE" type="integer">1</value>
  <value name="CATEGORY" type="string">HG</value>
  <value name="LICENSE" type="string">SPU MP3 decode bench built with PSL1GHT.</value>
  <value name="PARENTAL_LEVEL" type="integer">0</value>
  <value name="PS3_SYSTEM_VER" type="string">01.8000</value>
  <value name="RESOLUTION" type="integer">63</value>
  <value name="SOUND_FORMAT" type="integer">279</value>
  <value name="TITLE" type="string">$TITLE</value>
  <value name="TITLE_ID" type="string">$TITLE_ID</value>
  <value name="VERSION" type="string">$APP_VER</value>
</sfo>
EOF
"$SFO" --fromxml "$SFO_XML" "$STAGE/PARAM.SFO" >/dev/null
[[ -f "$ICON" ]] && cp "$ICON" "$STAGE/ICON0.PNG"

PKG_OUT="$OUT_DIR/$TITLE_ID-$APP_VER.pkg"
rm -f "$PKG_OUT"
"$PKG" --contentid="$CONTENT_ID" "$STAGE" "$PKG_OUT"

echo "package: staged app folder $STAGE"
echo "package: wrote $PKG_OUT"
ls -l "$PKG_OUT"
command -v sha256sum >/dev/null && sha256sum "$PKG_OUT"
