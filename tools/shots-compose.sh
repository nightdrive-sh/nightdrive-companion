#!/usr/bin/env bash
# tools/shots-compose.sh BACKGROUND OUT.jpg SHOT.png... — tools/shots-sim.sh's pictures as a release's or the docs'
# picture (Nightdrive #3054): each shot in a plain iPad (a dark bezel, the screen's round corners), side by side on
# BACKGROUND (a Nightdrive wallpaper), 2400 pixels wide as the earlier releases' pictures (WIDTH= another). An upright
# shot is a phone's (Nightdrive #5613): rounder corners, a thinner bezel and the Dynamic Island. Runs where ImageMagick 7
# is (`magick`), on Linux after `scp` of the shots.
set -euo pipefail
[ $# -ge 3 ] || { echo "usage: tools/shots-compose.sh BACKGROUND OUT.jpg SHOT.png..." >&2; exit 2; }
BG=$1 OUT=$2
shift 2
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

WIDTH=${WIDTH:-2400}  # the picture's width, as 0.5's and 0.6's
PAD=90              # around the iPads and between them
BEZEL=26            # the frame round the screen, at the screen's scale below
SCREEN_R=34         # the screen's corners
FRAME_R=$((SCREEN_R + BEZEL))
# Shots are the simulator's whole screen at 2x (2752x2064 on its side). Two things of the simulator's own go: the
# status bar's date in the simulator's language (the time stays, 9:41) and iPadOS's window corner handle.
DATE_BOX="110,10 260,52"
HANDLE_BOX=64

n=$#
iw=$(( (WIDTH - PAD * (n + 1)) / n ))     # one iPad's outer width
i=0
for shot in "$@"; do
  read -r sw sh < <(magick identify -format '%w %h\n' "$shot")
  if [ "$sh" -gt "$sw" ]; then
    # A phone upright (3x): its own corners (roundrectangle takes twice SCREEN_R, some 170 px), and the Dynamic Island the simulator's picture leaves out. No date
    # or window handle to clean: a phone's status bar has the time alone.
    SCREEN_R=85 BEZEL=22 FRAME_R=$((SCREEN_R + BEZEL))
    iw_=378 ih_=111 iy=33
    magick "$shot" -fill black -draw "roundrectangle $(((sw - iw_) / 2)),$iy $(((sw + iw_) / 2)),$((iy + ih_)) \
      $((ih_ / 2)),$((ih_ / 2))" "$TMP/clean.png"
  else
    bg=$(magick "$shot" -format '%[pixel:p{20,1000}]' info:)
    # The handle is mid grey (128,128,128) over the page's background: only its pixels go, not a tile's corner by it
    magick "$shot" -fill "$bg" -draw "rectangle $DATE_BOX" \
      -region "${HANDLE_BOX}x${HANDLE_BOX}+$((sw - HANDLE_BOX))+$((sh - HANDLE_BOX))" -fuzz 18% \
      -opaque 'rgb(128,128,128)' +region "$TMP/clean.png"
  fi
  # The screen's round corners, then the bezel round it
  magick "$TMP/clean.png" \( +clone -alpha extract -fill black -colorize 100 -fill white \
    -draw "roundrectangle 0,0 $((sw - 1)),$((sh - 1)) $((SCREEN_R * 2)),$((SCREEN_R * 2))" \) \
    -alpha off -compose CopyOpacity -composite "$TMP/screen.png"
  fw=$((sw + BEZEL * 4)) fh=$((sh + BEZEL * 4))
  magick -size "${fw}x${fh}" xc:none -fill '#101014' -stroke '#3a3a44' -strokewidth 4 \
    -draw "roundrectangle 2,2 $((fw - 3)),$((fh - 3)) $((FRAME_R * 2)),$((FRAME_R * 2))" \
    "$TMP/screen.png" -gravity center -compose over -composite -resize "${iw}x" "$TMP/ipad-$i.png"
  i=$((i + 1))
done

ih=$(magick identify -format '%h' "$TMP/ipad-0.png")
H=$((ih + PAD * 2))
# The wallpaper darkened, so the iPads stand out; each iPad casts a soft shadow
magick "$BG" -resize "${WIDTH}x${H}^" -gravity center -extent "${WIDTH}x${H}" -brightness-contrast -25x0 "$TMP/out.png"
for ((j = 0; j < n; j++)); do
  x=$((PAD + j * (iw + PAD)))
  magick "$TMP/ipad-$j.png" \( +clone -background black -shadow 60x24+0+16 \) +swap -background none -layers merge \
    +repage "$TMP/shadowed.png"
  # -shadow grows the picture by its blur on each side (2 sigma, 48 px) and offset
  magick "$TMP/out.png" "$TMP/shadowed.png" -gravity northwest -geometry "+$((x - 48))+$((PAD - 48))" \
    -compose over -composite "$TMP/out.png"
done
magick "$TMP/out.png" -quality 88 "$OUT"
echo "$OUT"
