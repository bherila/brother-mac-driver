#!/bin/bash
# Negative and positive cases for scripts/ppd-identity.sh, against fake PPDs in a temporary
# directory standing in for /etc/cups/ppd. Needs no CUPS, no queue and no printer, so it runs
# anywhere bash does.
#
# usage: scripts/ppd-identity-test.sh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
check="$repo_root/scripts/ppd-identity.sh"
work="$(mktemp -d)"
trap 'chmod -R u+rw "$work" 2>/dev/null || true; rm -rf "$work"' EXIT

failures=0
ran=0

write_ppd() {
    # $1 path, then the fields to write; each argument is a whole line.
    local path="$1"
    shift
    {
        echo '*PPD-Adobe: "4.3"'
        printf '%s\n' "$@"
        echo '*DefaultPageSize: Letter'
    } >"$path"
}

model='*ModelName: "Brother MFC-9330CDW"'
backend='*BRBackend: "pclxl"'
filter='*cupsFilter: "application/vnd.cups-raster 50 /Library/Printers/BrotherOSS/filter/rastertobrother"'

write_ppd "$work/expected.ppd" "$model" "$backend" "$filter"

# expect <pass|fail|usage> <description> <effective-ppd> [env assignments...]
# The PPD under test is $expected_ppd, so a case can swap it.
expected_ppd="$work/expected.ppd"
expect() {
    local want="$1" what="$2" effective="$3"
    shift 3
    local status=0
    env "$@" "$check" "$expected_ppd" "$effective" >"$work/out" 2>&1 || status=$?
    ran=$((ran + 1))
    local want_status=0
    case "$want" in
        fail) want_status=1 ;;
        usage) want_status=2 ;;
    esac
    if ((status != want_status)); then
        echo "FAIL: $what: expected $want, got exit status $status" >&2
        sed 's/^/    /' "$work/out" >&2
        failures=$((failures + 1))
    else
        echo "ok: $what ($want)"
    fi
}

# The identical file, and one that differs only where cupsd rewrites it.
cp "$work/expected.ppd" "$work/same.ppd"
expect pass "identical PPD" "$work/same.ppd"
write_ppd "$work/rewritten.ppd" "$model" "$backend" "$filter"
sed -i.bak 's/^\*DefaultPageSize: .*/*DefaultPageSize: A4/' "$work/rewritten.ppd"
expect pass "only a Default* line differs" "$work/rewritten.ppd"
printf '%s\r\n' '*PPD-Adobe: "4.3"' "$model" "$backend" "$filter" >"$work/crlf.ppd"
expect pass "CRLF line endings" "$work/crlf.ppd"

# Unreadable or missing.
expect fail "missing effective PPD" "$work/nonexistent.ppd"
expect fail "a directory instead of a PPD" "$work"
cp "$work/expected.ppd" "$work/unreadable.ppd"
chmod 000 "$work/unreadable.ppd"
if [[ -r "$work/unreadable.ppd" ]]; then
    # Root reads through mode 000, so the case cannot be staged here; CI runs as a normal user.
    echo "skip: unreadable effective PPD (running as root, which can read it anyway)"
else
    expect fail "unreadable effective PPD" "$work/unreadable.ppd"
    expect pass "unreadable effective PPD, best-effort requested" "$work/unreadable.ppd" PPD_IDENTITY=best-effort
fi
expect pass "missing effective PPD, best-effort requested" "$work/nonexistent.ppd" PPD_IDENTITY=best-effort
expect usage "an unknown PPD_IDENTITY mode is refused, not taken as best-effort" "$work/nonexistent.ppd" PPD_IDENTITY=off

# A required field missing from one side, or from both.
write_ppd "$work/no-model.ppd" "$backend" "$filter"
expect fail "*ModelName missing" "$work/no-model.ppd"
write_ppd "$work/no-backend.ppd" "$model" "$filter"
expect fail "*BRBackend missing" "$work/no-backend.ppd"
write_ppd "$work/no-filter.ppd" "$model" "$backend"
expect fail "*cupsFilter missing" "$work/no-filter.ppd"
write_ppd "$work/expected-no-filter.ppd" "$model" "$backend"
cp "$work/expected-no-filter.ppd" "$work/also-no-filter.ppd"
expected_ppd="$work/expected-no-filter.ppd"
expect fail "*cupsFilter missing from both files is not a match" "$work/also-no-filter.ppd"
expected_ppd="$work/expected.ppd"

# A required field present but different.
write_ppd "$work/other-model.ppd" '*ModelName: "Brother HL-2140 series"' "$backend" "$filter"
expect fail "mismatched model name" "$work/other-model.ppd"
write_ppd "$work/other-backend.ppd" "$model" '*BRBackend: "brother-mono"' "$filter"
expect fail "mismatched backend" "$work/other-backend.ppd"
write_ppd "$work/other-filter.ppd" "$model" "$backend" \
    '*cupsFilter: "application/vnd.cups-raster 50 /usr/local/libexec/rastertobrother"'
expect fail "changed filter path" "$work/other-filter.ppd"
write_ppd "$work/other-cost.ppd" "$model" "$backend" \
    '*cupsFilter: "application/vnd.cups-raster 0 /Library/Printers/BrotherOSS/filter/rastertobrother"'
expect fail "changed filter line, same path" "$work/other-cost.ppd"
write_ppd "$work/extra-filter.ppd" "$model" "$backend" "$filter" \
    '*cupsFilter: "application/pdf 0 /usr/libexec/cups/filter/other"'
expect fail "an extra *cupsFilter line" "$work/extra-filter.ppd"

if ((failures)); then
    echo "$failures of $ran PPD identity cases failed" >&2
    exit 1
fi
echo "all $ran PPD identity cases behaved"
