#!/bin/sh
# Local Inkscape adapter. Only the caller's fresh SVG with one sanitized embedded
# raster is accepted by the app. Neither transcript nor source filename is ever
# concatenated into an Inkscape action. No eval, shell command input or network.
set -eu
export LC_ALL=C
umask 077
bad() { printf '%s\n' "$1" >&2; exit 2; }
integer() { case "$1" in ''|*[!0-9]*|0?*) return 1;; esac; [ "${#1}" -le 4 ]; }
geometry() {
  integer "$1" && integer "$2" && integer "$3" || bad 'invalid state'
  [ "$1" -ge 20 ] && [ "$1" -le 96 ] && [ "$2" -ge 0 ] && [ "$2" -le 100 ] && [ "$3" -ge 0 ] && [ "$3" -le 100 ] || bad 'state outside canvas'
  [ $((2*$2-$1)) -ge 0 ] && [ $((2*$2+$1)) -le 200 ] && [ $((2*$3-$1)) -ge 0 ] && [ $((2*$3+$1)) -le 200 ] || bad 'image outside canvas'
  case "$4" in original|mono|warm|cool) :;; *) bad 'bad tone';; esac
}
language() {
  [ "${#1}" -le 256 ] || bad 'say a single step'
  # Strip terminal punctuation only, not conjunctions/numbers or quoted substrings.
  phrase=$(printf '%s' "$1" | tr 'A-Z' 'a-z' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  for _ in 1 2; do case "$phrase" in *.) phrase=${phrase%.};; *!) phrase=${phrase%!};; *。) phrase=${phrase%。};; *！) phrase=${phrase%！};; esac; done
  case "$phrase" in
   smaller|'make it smaller'|'make the photo smaller'|'shrink the photo'|缩小|缩小一点|把照片缩小一点|小さくして) cmd=smaller;;
   larger|'make it bigger'|'make the photo bigger'|'enlarge the photo'|放大|放大一点|把照片放大一点|大きくして) cmd=larger;;
   left|'move left'|'move it left'|'move the photo left'|往左移|往左移一点|向左移动|把照片往左移一点|左に移動) cmd=left;;
   right|'move right'|'move it right'|'move the photo right'|往右移|往右移一点|向右移动|把照片往右移一点|右に移動) cmd=right;;
   up|'move up'|向上移动|往上移|上に移動) cmd=up;;
   down|'move down'|向下移动|往下移|下に移動) cmd=down;;
   mono|grayscale|'black and white'|'black-and-white'|'make it black and white'|'make it black-and-white'|'make the photo black and white'|黑白|改成黑白|把照片改成黑白|モノクロにして) cmd=mono;;
   warm|warmer|'make it warmer'|暖色|调暖一点|调成暖色|暖色にして) cmd=warm;;
   cool|cooler|'make it cooler'|冷色|调冷一点|调成冷色|寒色にして) cmd=cool;;
   original|'restore original colors'|恢复原色|原来的颜色|元の色に戻して) cmd=original;;
   *) bad 'say one supported edit';;
  esac
}
case "${1:-}" in
 --next)
   [ "$#" -eq 6 ] || bad 'usage'; shift
   geometry "$1" "$2" "$3" "$4"; s=$1; x=$2; y=$3; tone=$4; language "$5"
   case "$cmd" in
    smaller) s=$((s-10)); [ "$s" -ge 20 ] || s=20;;
    larger) s=$((s+10)); [ "$s" -le 96 ] || s=96;;
    left) x=$((x-8));; right) x=$((x+8));; up) y=$((y-8));; down) y=$((y+8));;
    original|mono|warm|cool) tone=$cmd;;
   esac
   # When enlarging by an edge, nudge the centre just enough to keep the image visible.
   lo=$(((s+1)/2)); hi=$((100-lo))
   [ "$x" -ge "$lo" ] || x=$lo; [ "$x" -le "$hi" ] || x=$hi
   [ "$y" -ge "$lo" ] || y=$lo; [ "$y" -le "$hi" ] || y=$hi
   geometry "$s" "$x" "$y" "$tone"; printf '%s %s %s %s\n' "$s" "$x" "$y" "$tone";;
 --render)
   [ "$#" -eq 9 ] || bad 'usage'; shift
   ink=$1; source=$2; cw=$3; ch=$4; s=$5; cx=$6; cy=$7; tone=$8
   [ -x "$ink" ] && [ -f "$source" ] || bad 'editor or document unavailable'
   [ ! -e edited.svg ] && [ ! -e preview.png ] || bad 'not a fresh preview directory'
   geometry "$s" "$cx" "$cy" "$tone"; integer "$cw" && integer "$ch" || bad 'bad canvas'
   [ "$cw" -ge 16 ] && [ "$cw" -le 1600 ] && [ "$ch" -ge 16 ] && [ "$ch" -le 1600 ] || bad 'bad canvas'
   w=$(((cw*s+50)/100)); h=$(((ch*s+50)/100)); x=$(((cw*cx+50)/100-w/2)); y=$(((ch*cy+50)/100-h/2))
   case "$tone" in original) f=none;; mono) f='url(#tf-mono)';; warm) f='url(#tf-warm)';; cool) f='url(#tf-cool)';; esac
   # The only action target is the adapter-created image, never the document chosen by name.
   acts="select-by-id:tf-photo;object-set-attribute:x,$x;object-set-attribute:y,$y;object-set-attribute:width,$w;object-set-attribute:height,$h;object-set-attribute:filter,$f;export-filename:edited.svg;export-do"
   child=''
   interrupted() { trap - HUP INT TERM; if [ -n "$child" ]; then kill "$child" 2>/dev/null || :; wait "$child" 2>/dev/null || :; fi; exit 130; }
   trap interrupted HUP INT TERM
   run() { "$@" & child=$!; if wait "$child"; then child=''; else code=$?; child=''; exit "$code"; fi; }
   # Inkscape resolves a relative export name next to the open SVG, so use a fixed
   # local basename in our unique per-preview directory (never the user's directory).
   cp "$source" source.svg
   run "$ink" source.svg "--actions=$acts" > /dev/null 2>errors.log
   [ -s edited.svg ] || bad 'no edited document'
   # Reopen the saved document once. Render and verify its geometry in that
   # second Inkscape process, avoiding a third startup on every voice action.
   run "$ink" edited.svg "--actions=export-area-page;export-filename:preview.png;export-do;query-all" >bounds.csv 2>>errors.log
   [ -s preview.png ] || bad 'no rendered preview'
   awk -F, -v x="$x" -v y="$y" -v w="$w" -v h="$h" 'function abs(v){return v<0?-v:v} $1=="tf-photo"{n++;good=(NF==5 && abs($2-x)<1 && abs($3-y)<1 && abs($4-w)<1 && abs($5-h)<1)} END{exit !(n==1 && good)}' bounds.csv || bad 'edited bounds did not verify'
   printf '%s %s %s %s\n' "$x" "$y" "$w" "$h";;
 *) bad 'unknown mode';;
esac
