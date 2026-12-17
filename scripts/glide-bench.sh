#!/usr/bin/env bash
# Glide replay bench on Linux, live: a private X server (Xvfb), a private
# D-Bus session, the AT-SPI bus and gtk3-widget-factory, then the bench
# against them. Everything it starts is stopped when it exits.
#
# Usage:
#   scripts/glide-bench.sh [--out DIR] [--fake] [bench options...]
#
#   --out DIR   where live.json and live.md go (default zig-out/glide-bench)
#   --fake      also run the fake-backend bench (fake.json, fake.md)
#   bench options are passed on, e.g. --runs 20 --cold 5 --settle --task gtk.select
#
# Needs: zig, xvfb-run (Xvfb), dbus-run-session, at-spi-bus-launcher and
# gtk3-widget-factory (Debian/Ubuntu: xvfb dbus-x11 at-spi2-core gtk-3-examples).
# GLIDE_BENCH_BIN may name a bench binary built already.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/zig-out/glide-bench"
FAKE=0
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
  --out) OUT=$2; shift 2 ;;
  --fake) FAKE=1; shift ;;
  -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
  *) ARGS+=("$1"); shift ;;
  esac
done
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

need() { command -v "$1" >/dev/null 2>&1 || { echo "glide-bench: $1 is missing ($2)" >&2; exit 2; }; }
need zig "https://ziglang.org"
need xvfb-run "package xvfb"
need dbus-run-session "package dbus"
need gtk3-widget-factory "package gtk-3-examples"
BUS_LAUNCHER=""
for p in /usr/libexec/at-spi-bus-launcher /usr/lib/at-spi2-core/at-spi-bus-launcher /usr/lib/at-spi2/at-spi-bus-launcher; do
  [ -x "$p" ] && BUS_LAUNCHER=$p && break
done
[ -n "$BUS_LAUNCHER" ] || { echo "glide-bench: at-spi-bus-launcher is missing (package at-spi2-core)" >&2; exit 2; }

# Build once, outside the timed session. ReleaseFast like a shipping build.
BIN=${GLIDE_BENCH_BIN:-}
if [ -z "$BIN" ]; then
  BIN="$OUT/glide-bench"
  echo "glide-bench: building $BIN"
  (cd "$ROOT" && zig build-exe -O ReleaseFast -lc src/glide/bench.zig --name glide-bench -femit-bin="$BIN")
fi

FAKE_RC=0
if [ "$FAKE" = 1 ]; then
  echo "glide-bench: fake backend"
  "$BIN" --backend fake --json "$OUT/fake.json" --md "$OUT/fake.md" "${ARGS[@]}" >/dev/null || FAKE_RC=$?
  echo "glide-bench: wrote $OUT/fake.md (exit $FAKE_RC)"
fi

# The session script runs inside xvfb-run (a free display) and
# dbus-run-session (a private bus), so it never touches the user's desktop.
SESSION=$(mktemp "$OUT/session.XXXXXX.sh")
trap 'rm -f "$SESSION"' EXIT
cat >"$SESSION" <<'EOS'
set -u
export NO_AT_BRIDGE=0 GTK_MODULES=gail:atk-bridge GNOME_ACCESSIBILITY=1
"$BUS_LAUNCHER" --launch-immediately >"$OUT/atspi.log" 2>&1 &
BUS=$!
sleep 1
gtk3-widget-factory >"$OUT/gtk.log" 2>&1 &
GWF=$!
# Wait for the window to be up and on the bus.
sleep 3
set +e
"$BIN" --backend live --json "$OUT/live.json" --md "$OUT/live.md" "$@"
RC=$?
kill $GWF $BUS 2>/dev/null
sleep 0.5
kill -9 $GWF $BUS 2>/dev/null
exit $RC
EOS
export BUS_LAUNCHER OUT BIN
set +e
xvfb-run -a -s "-screen 0 1280x800x24" dbus-run-session -- bash "$SESSION" "${ARGS[@]}"
RC=$?
set -e
echo "glide-bench: wrote $OUT/live.md and $OUT/live.json (exit $RC)"
[ "$RC" = 0 ] && RC=$FAKE_RC
exit $RC
