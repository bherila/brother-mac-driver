#!/bin/bash
# Exercise queue selection with an installed test PPD and no real submissions.
# CI supplies the test listener's queue. Stub every CUPS command, including lp.
set -euo pipefail
cd "$(dirname "$0")/.."
export QUEUE=${1:?pass the listener queue}
[[ "$QUEUE" == BrotherOSS_Test ]] || exit 1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$work:$PATH" SENT="$work/submitted"
cat >"$work/lpstat" <<'STUB'
#!/bin/bash
case "$1" in
    -v)
        echo "device for $QUEUE: usb://Brother/Example?serial=PRIVATE"
        if [[ $SCENARIO == ambiguous ]]; then
            echo "device for $QUEUE: usb://Brother/Example?serial=OTHER"
        fi ;;
    -p) echo "printer $QUEUE ${PAUSED:-is idle. enabled} since today" ;;
    -a) echo "$QUEUE accepting requests since today" ;;
esac
STUB
cat >"$work/lpinfo" <<'STUB'
#!/bin/bash
case "$SCENARIO" in
    offline) echo "direct usb://Brother/Example?serial=OTHER" ;;
    failed) exit 1 ;;
    *) echo "direct usb://Brother/Example?serial=PRIVATE" ;;
esac
STUB
cat >"$work/lp" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >>"$SENT"
STUB
chmod +x "$work"/lp*
for scenario in offline failed ambiguous; do
    if SCENARIO=$scenario scripts/printer.sh test-print >"$work/log" 2>&1; then exit 1; fi
    if grep -E 'PRIVATE|OTHER' "$work/log"; then exit 1; fi
done
if PAUSED=disabled scripts/printer.sh test-print; then exit 1; fi
scripts/printer.sh doctor
DRY_RUN=1 scripts/printer.sh test-print
test ! -e "$SENT"
scripts/printer.sh test-print
test "$(wc -l <"$SENT")" -eq 1
grep -F -- "-d $QUEUE -n 1 -o media=Letter" "$SENT"
