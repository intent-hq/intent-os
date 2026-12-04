#!/bin/bash
# Board quirks and hinge angle with fake data (no hardware, no root):
#   1. DMI strings -> matching entries, kernel arguments, packages, module
#      options and i2c devices (MiniBook X U300 and N150, a QEMU VM, a Mac).
#   2. Boot-time apply and udev labels against a fake sysfs.
#   3. The live ISO's GRUB script (and its syntax, with grub-script-check).
#   4. Hinge angle: the 18 recorded U300 readings, and the default
#      calibration on synthetic readings.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BASE=$ROOT/packages/intent-os-base/files
QUIRKS=$BASE/usr/lib/intent-os/quirks
HINGE=$BASE/usr/lib/intent-os/hinge
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export INTENT_OS_QUIRKS_DIR=$BASE/usr/share/intent-os/quirks.d INTENT_OS_QUIRKS=$QUIRKS
failures=0

check() {  # check NAME EXPECTED ACTUAL
  if [[ $2 == "$3" ]]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

machine() {  # machine NAME SYS_VENDOR PRODUCT_NAME CHASSIS_TYPE
  local dir=$TMP/dmi/$1
  mkdir -p "$dir"
  printf '%s\n' "$2" > "$dir/sys_vendor"
  printf '%s\n' "$3" > "$dir/product_name"
  printf '%s\n' "$4" > "$dir/chassis_type"
  export INTENT_OS_DMI_DIR=$dir
}

panel="video=DSI-1:panel_orientation=right_side_up fbcon=rotate:1"

# 1. Matching.
machine u300 "CHUWI Innovation And Technology(ShenZhen)co.,Ltd" "MiniBook X" 31
check "U300 entries" "chuwi-minibook-x chuwi-minibook-x-u300" "$("$QUIRKS" match | paste -sd' ')"
check "U300 kernel args" "$panel" "$("$QUIRKS" kernel-args)"
check "U300 packages" "linux-headers minibook-lid-wake-dkms minibook-dsi-reinit-dkms" "$("$QUIRKS" packages)"
check "U300 module options" "options minibook_dsi_reinit active=1" "$("$QUIRKS" modprobe-conf)"
check "U300 i2c devices" "i2c-3 mxc4005 0x15 accel-base" "$("$QUIRKS" get i2c_device)"
check "U300 hinge zero" "0" "$("$QUIRKS" get hinge_zero)"

machine u300-padded "CHUWI Innovation And Technology(ShenZhen)co.,Ltd" "MiniBook X  " 31
check "trailing spaces in the product name" "chuwi-minibook-x chuwi-minibook-x-u300" "$("$QUIRKS" match | paste -sd' ')"

machine n150 "CHUWI Innovation And Technology(ShenZhen)co.,Ltd" "MiniBook X" 10
check "N150 entries" "chuwi-minibook-x" "$("$QUIRKS" match | paste -sd' ')"
check "N150 kernel args" "$panel" "$("$QUIRKS" kernel-args)"
check "N150 packages" "" "$("$QUIRKS" packages)"
check "N150 i2c devices" "" "$("$QUIRKS" get i2c_device)"

machine minibook-other "CHUWI Innovation And Technology(ShenZhen)co.,Ltd" "MiniBook X Pro" 31
check "other Chuwi models" "" "$("$QUIRKS" match)"

machine qemu "QEMU" "Standard PC (Q35 + ICH9, 2009)" 1
check "QEMU entries" "" "$("$QUIRKS" match)"
check "QEMU kernel args" "" "$("$QUIRKS" kernel-args)"
check "QEMU packages" "" "$("$QUIRKS" packages)"
check "QEMU module options" "" "$("$QUIRKS" modprobe-conf)"

machine mac "Apple Inc." "MacBookAir7,1" 9
check "Mac entries" "" "$("$QUIRKS" match)"

INTENT_OS_DMI_DIR=$TMP/no-dmi
check "no DMI (Apple silicon, VMs)" "" "$("$QUIRKS" match)"

# 2. Boot-time apply and udev labels.
sys=$TMP/sys run=$TMP/run conf=$TMP/modprobe.d/intent-os-quirks.conf
export INTENT_OS_SYSFS=$sys INTENT_OS_RUN_DIR=$run INTENT_OS_MODPROBE_CONF=$conf
mkdir -p "$sys/bus/i2c/devices/i2c-3" "$sys/bus/iio/devices" \
  "$sys/devices/i2c-1/i2c-MDA6655:00/iio:device0" "$sys/devices/i2c-3/3-0015/iio:device1" \
  "$sys/devices/other/iio:device2"
: > "$sys/bus/i2c/devices/i2c-3/new_device"
for n in 0 1 2; do
  ln -s "$(find "$sys/devices" -name "iio:device$n")" "$sys/bus/iio/devices/iio:device$n"
done

machine u300 "CHUWI Innovation And Technology(ShenZhen)co.,Ltd" "MiniBook X" 31
"$QUIRKS" apply
check "apply adds the base accelerometer" "mxc4005 0x15" "$(cat "$sys/bus/i2c/devices/i2c-3/new_device")"
check "apply writes module options" "options minibook_dsi_reinit active=1" "$(grep -v '^#' "$conf")"
check "write-modprobe is quiet when unchanged" "" "$("$QUIRKS" write-modprobe)"
: > "$sys/bus/i2c/devices/i2c-3/new_device"
mkdir -p "$sys/bus/i2c/devices/3-0015"
"$QUIRKS" apply
check "apply skips an existing device" "" "$(cat "$sys/bus/i2c/devices/i2c-3/new_device")"

for n in 0 1 2; do "$QUIRKS" iio-added "iio:device$n"; done
check "display accelerometer label" "$sys/bus/iio/devices/iio:device0" "$(readlink "$run/iio/accel-display")"
check "base accelerometer label" "$sys/bus/iio/devices/iio:device1" "$(readlink "$run/iio/accel-base")"
check "no other labels" "accel-base accel-display" "$(cd "$run/iio" && printf '%s\n' * | paste -sd' ')"

machine qemu "QEMU" "Standard PC (Q35 + ICH9, 2009)" 1
rm -rf "$run"
: > "$sys/bus/i2c/devices/i2c-3/new_device"
rmdir "$sys/bus/i2c/devices/3-0015"
"$QUIRKS" apply
check "QEMU: apply adds no device" "" "$(cat "$sys/bus/i2c/devices/i2c-3/new_device")"
check "QEMU: apply removes old module options" "absent" "$([[ -e $conf ]] && echo present || echo absent)"
for n in 0 1 2; do "$QUIRKS" iio-added "iio:device$n"; done
check "QEMU: no labels" "absent" "$([[ -e $run ]] && echo present || echo absent)"
unset INTENT_OS_SYSFS INTENT_OS_RUN_DIR INTENT_OS_MODPROBE_CONF

# 3. GRUB script: every match_ key of an entry with kernel arguments.
grub=$("$QUIRKS" grub)
check "GRUB vendor test" 1 "$(grep -A1 -- "--type 1 --get-string 4 --set intent_os_dmi; then" <<<"$grub" | grep -c "^if regexp '^CHUWI' \"\$intent_os_dmi\"; then$")"
check "GRUB product test" 1 "$(grep -c "if regexp '^MiniBook X \*\$'" <<<"$grub")"
check "GRUB kernel args" 1 "$(grep -cF "set intent_os_hw_args=\"\$intent_os_hw_args $panel\"" <<<"$grub")"
check "GRUB blocks close" "$(grep -c '^if ' <<<"$grub")" "$(grep -c '^fi$' <<<"$grub")"
if command -v grub-script-check >/dev/null; then
  check "GRUB syntax" ok "$(grub-script-check <<<"$grub" >/dev/null 2>&1 && echo ok)"
else
  echo "skip GRUB syntax: no grub-script-check"
fi

# 4. Hinge angle.
if command -v python3 >/dev/null; then
  machine u300 "CHUWI Innovation And Technology(ShenZhen)co.,Ltd" "MiniBook X" 31
  while IFS=$'\t' read -r id base display want; do
    [[ $id == \#* ]] && continue
    out=$("$HINGE" --angle "$base" "$display")
    check "U300 $id ($out)" "$want" "${out##*state=}"
  done < "$ROOT/tests/data/u300-hinge.tsv"

  # Default calibration, standard device frame: the base reads +z when flat;
  # the display at opening angle t reads (0, sin t, -cos t).
  machine qemu "QEMU" "Standard PC (Q35 + ICH9, 2009)" 1
  for t in 5 60 100 180 250 300 355; do
    display=$(python3 -c "import math; t = math.radians($t); print(f'0,{math.sin(t):.4f},{-math.cos(t):.4f}')")
    out=$("$HINGE" --angle 0,0,1 "$display")
    case $t in 250|300) want=tablet ;; *) want=laptop ;; esac
    check "default calibration, opened $t degrees ($out)" "angle=$t.0 $want" "$(sed -E 's/ tilt=[^ ]*//; s/state=//' <<<"$out")"
  done
  out=$("$HINGE" --angle 1,0,0 0,0,1)
  check "base along the hinge: no angle" "angle=none" "${out%% *}"
else
  echo "skip hinge tests: no python3"
fi

(( failures == 0 )) || { echo "$failures failed"; exit 1; }
echo "all passed"
