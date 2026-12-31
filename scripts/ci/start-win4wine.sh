#!/bin/bash
set -euo pipefail

export DISPLAY="${DISPLAY:-:0}"
export BOX64_DYNAREC="${BOX64_DYNAREC:-1}"
export BOX64_NOBANNER="${BOX64_NOBANNER:-1}"
export WINEPREFIX="${WINEPREFIX:-/root/.win4wine}"
export HOME="${HOME:-/root}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-$(id -u)}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
  DBUS_SESSION_BUS_ADDRESS="$(dbus-daemon --session --fork --print-address 2>/dev/null || true)"
  export DBUS_SESSION_BUS_ADDRESS
fi

if [ -x /opt/win4wine/.local/bridge/bridge-wm ]; then
  /opt/win4wine/.local/bridge/bridge-wm >/tmp/bridge-wm.log 2>&1 &
  sleep 1
fi

if [ -x /usr/local/bin/reactos-shell-session ]; then
  exec /usr/local/bin/reactos-shell-session
fi

if [ -x /opt/win4wine/.local/wine-box64/bin/wine ]; then
  WINE=/opt/win4wine/.local/wine-box64/bin/wine
else
  WINE=/opt/win4wine/.local/wine-install/bin/wine
fi
mkdir -p "$WINEPREFIX"
export WINELOADER="${WINE%/*}/wine"
export WINESERVER="${WINE%/*}/wineserver"
exec "$WINE" explorer.exe /desktop=shell,1280x720
