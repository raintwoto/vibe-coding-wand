#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../dist/VibeWand.app/Contents/Resources/Pen"
serial="${1:?USB serial required}"
pen(){ ./adb -s "$serial" "$@"; }
root=$(pen shell 'mktemp -d /tmp/vibe-stage.XXXXXX' |tr -d '\r\n')
[[ "$root" =~ ^/tmp/vibe-stage[.][a-zA-Z0-9]{6}$ ]] || exit 1
temp=$(mktemp -d)
trap 'rm -rf "$temp"; pen shell "rm -rf $root"' EXIT
sed "s|^base=/userdata$|base=$root|" device.sh > "$temp/device.sh"
grep -q "^base=$root$" "$temp/device.sh"
! grep -q '/userdata' "$temp/device.sh" || exit 1
pen shell "mkdir -p $root/.wand-stage/assets $root/vibewand; echo prior > $root/vibewand/Main.qml; echo test > $root/.wand-stage/.wand-pair; echo test > $root/.wand-stage/.wand-host"
pen push "$temp/device.sh" "$root/device.sh" >/dev/null 2>&1
while read -r hash f; do
  pen push "payload/$f" "$root/.wand-stage/$f" </dev/null >/dev/null 2>&1
  pen shell "sha256sum $root/.wand-stage/$f" </dev/null |grep -q "^$hash "
done <payload/SHA256SUMS
pen shell "sh $root/device.sh install && test -x $root/system/dicpen && test -x $root/vibewand/penmoused && cmp $root/vibewand/Main.qml $root/.wand-stage/Main.qml && echo INSTALLED" | tee "$temp/report"
grep -q INSTALLED "$temp/report"
pen shell "sh $root/device.sh restore && test ! -e $root/system/dicpen && grep -q prior $root/vibewand/Main.qml && echo RESTORED" |tee "$temp/report"
grep -q RESTORED "$temp/report"
