#!/bin/bash
# Diagnose the installed driver or submit one calibration page to a matching local queue.
set -euo pipefail
# Use the same local scheduler as /etc/cups/ppd. The socket also allows
# lpinfo to authenticate the local user without prompting for credentials.
export LC_ALL=C CUPS_SERVER=/private/var/run/cupsd
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; exit 1; }
case "${1:-}" in doctor|test-print) mode=$1 ;; *) fail "Run $0 doctor or $0 test-print." ;; esac
tool=/Library/Printers/BrotherOSS/bin/pxltool
filter=/Library/Printers/BrotherOSS/filter/rastertobrother
[[ -x "$tool" && -x "$filter" ]] || fail "Driver files missing. Install the driver package first."
echo "Installed filter and pxltool found."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$tool" ppd --out "$work" >/dev/null
# Use our effective queue PPD, never the user's default printer. Keep URIs
# (which can contain USB serial numbers or network credentials) out of output.
listing=$(lpstat -v 2>/dev/null) || fail "Cannot list local print queues. Check Printers & Scanners."
count=0
while read -r device for_word dest uri; do
    [[ "$device $for_word" == "device for" ]] || continue
    name=${dest%:}
    [[ "$name" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || continue
    [[ -z "${QUEUE:-}" || "$name" == "$QUEUE" ]] || continue
    ppd="/etc/cups/ppd/$name.ppd"
    [[ -r "$ppd" ]] || continue
    for expected in "$work"/Brother-*.ppd; do
        if PPD_IDENTITY=strict scripts/ppd-identity.sh "$expected" "$ppd" >/dev/null 2>&1; then
            count=$((count+1))
            queue=$name
            address=$uri
            model=$(sed -n 's/^\*ModelName: "Brother \(.*\)"$/\1/p' "$expected")
            echo "Queue $queue uses brother-mac-driver for $model."
            break
        fi
    done
done <<<"$listing"
(( count > 0 )) || fail "No matching readable driver queue. In Printers & Scanners select this driver for your model."
(( count == 1 )) || fail "Choose one of the listed queues with QUEUE=name $0 $mode."
state=$(lpstat -p "$queue") || fail "Cannot read printer state."
[[ "$state" == "printer $queue "* && "$state" == *" enabled "* && "$state" != *" disabled "* ]] || fail "Queue paused. Resume it in Print Centre."
accept=$(lpstat -a "$queue") || fail "Cannot check whether the queue accepts jobs."
[[ "$accept" == "$queue accepting requests"* ]] || fail "Queue is rejecting jobs."
echo "Queue enabled and accepting jobs."
if [[ "$address" == usb://* ]]; then
    devices=$(lpinfo --include-schemes usb -v 2>/dev/null) || fail "Cannot query USB printers."
    grep -Fxq "direct $address" <<<"$devices" || fail "USB printer missing. Check power, cable and accessory permission."
    echo "USB printer detected."
else
    echo "Non-USB queue. Physical connection untested."
fi
[[ "$mode" == test-print ]] || exit 0
"$tool" testpdf --out "$work/test.pdf" --model "$model" --size Letter --pages 1 --gray yes
if [[ -n "${DRY_RUN:-}" ]]; then
    echo "Preview only. One US Letter calibration page for $queue. Nothing sent."
    exit 0
fi
lp -d "$queue" -n 1 -o media=Letter -o sides=one-sided -o number-up=1 -o print-scaling=none \
    -t 'Brother calibration' "$work/test.pdf"
