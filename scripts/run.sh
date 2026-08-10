#!/usr/bin/env bash
# Run the LÖVE2D Pokémon Red port (macOS-friendly).
#
# Assumes scripts/setup.sh has been run once (generated data present and
# LÖVE installed).  Extra arguments are passed through to LÖVE.
#
# Link play is peer-to-peer (lua-enet, bundled with LÖVE): one player
# picks HOST A GAME in START > LINK and reads out the address shown;
# the other picks JOIN A GAME and types it in.  UDP port 7777 by
# default (override with POKEPORT_LINK_PORT on both sides).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

fail() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[ -f "$ROOT/data/generated/maps.lua" ] \
  || fail "generated data missing,  run scripts/setup.sh first"

find_love() {
  [ -x "$ROOT/.bazinga/love-macos/love.app/Contents/MacOS/love" ] \
    && { echo "$ROOT/.bazinga/love-macos/love.app/Contents/MacOS/love"; return; }
  command -v love >/dev/null 2>&1 && { echo "love"; return; }
  for app in "/Applications/love.app" "$HOME/Applications/love.app"; do
    if [ -x "$app/Contents/MacOS/love" ]; then
      echo "$app/Contents/MacOS/love"
      return
    fi
  done
  return 1
}

LOVE_BIN="$(find_love)" \
  || fail "LÖVE not found,  run scripts/setup.sh (or install from https://love2d.org)"

# Nintendo's Switch 2 Pro Controller stays silent over USB until it receives
# its initialization handshake.  The project-local helper is optional: when
# installed, wake the controller before SDL opens it.  Failure is harmless
# when the controller is unplugged or already awake.
SWITCH2_HELPER="$ROOT/tools/procon2-mac/.build/release/procon2"
if [ -x "$SWITCH2_HELPER" ]; then
  "$SWITCH2_HELPER" enable >/dev/null 2>&1 || true
fi

# LÖVE 11.5's bundled SDL predates the Switch 2 controller.  Its HID report
# uses four axes and 21 buttons (the D-pad is buttons rather than a hat), so
# supply the mapping that SDL's older controller database lacks.  Nintendo's
# physical A/B positions are mapped directly to the game's A/B actions.
export SDL_GAMECONTROLLERCONFIG="030002697e0500006920000001020000,Nintendo Switch 2 Pro Controller,a:b1,b:b0,x:b3,y:b2,back:b14,start:b6,guide:b16,leftstick:b15,rightstick:b7,leftshoulder:b12,rightshoulder:b4,dpup:b11,dpdown:b8,dpleft:b10,dpright:b9,leftx:a0,lefty:a1~,rightx:a2,righty:a3~,lefttrigger:b13,righttrigger:b5,platform:Mac OS X,"

exec "$LOVE_BIN" "$ROOT" "$@"
