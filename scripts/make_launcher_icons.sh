#!/usr/bin/env bash
# Hermes Gateway Android launcher ikonlarini kaynak gorselden uretir.
# Kaynak: docs/hermes-gateway-logo.png (2048x2048, tam-tasma sanat eseri).
# Uretilen:
#   mipmap-*/ic_launcher.png            -> legacy kare ikon (Android < 8 yedegi)
#   mipmap-*/ic_launcher_foreground.png -> adaptive ikonun 108dp on katmani
# Elle yazili sabit dosyalar (bu betik dokunmaz):
#   mipmap-anydpi-v26/ic_launcher.xml   (foreground=@mipmap/ic_launcher_foreground,
#                                        background=@color/ic_launcher_background)
#   values/ic_launcher_background.xml   (asagida kenar renginden uretilir)
# NOT: on katman bilerek 108dp'yi tam doldurur (tam-tasma gorunum). Bos ya da
# transparan bir drawable KULLANMA: PackageManager ikonu yukleyemez ve sistem
# varsayilan/robot ikonuna duser (bkz. docs/index.md 2026-10-04).
# Logo degisince: bu betigi calistir + pubspec version bump + yeniden build.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/docs/hermes-gateway-logo.png}
RES=$ROOT/HermesGateway/android/app/src/main/res
[ -f "$SRC" ] || { echo "kaynak gorsel yok: $SRC" >&2; exit 1; }
for pair in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  n=${pair%%:*}; s=${pair##*:}
  magick "$SRC" -resize ${s}x${s} -strip "PNG24:$RES/mipmap-$n/ic_launcher.png"
done
for pair in mdpi:108 hdpi:162 xhdpi:216 xxhdpi:324 xxxhdpi:432; do
  n=${pair%%:*}; s=${pair##*:}
  magick "$SRC" -resize ${s}x${s}^ -gravity center -extent ${s}x${s} -strip "PNG24:$RES/mipmap-$n/ic_launcher_foreground.png"
done
BG=$(magick "$SRC" \( +clone -gravity northwest -crop 220x220+0+0 +repage \) \( +clone -gravity northeast -crop 220x220+0+0 +repage \) \( +clone -gravity southwest -crop 220x220+0+0 +repage \) \( +clone -gravity southeast -crop 220x220+0+0 +repage \) -delete 0 +append -resize 1x1 -format '%[hex:p{0,0}]' info:)
cat > "$RES/values/ic_launcher_background.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#$BG</color>
</resources>
EOF
echo "ikonlar uretildi: $RES (arka plan #$BG)"
