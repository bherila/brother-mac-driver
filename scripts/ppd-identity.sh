#!/bin/bash
# Checks that the PPD a CUPS queue is running is the PPD under test.
#
# usage: scripts/ppd-identity.sh <ppd-under-test> <queue's-effective-ppd>
#   PPD_IDENTITY=strict (the default) fails when the queue's PPD cannot be read.
#   PPD_IDENTITY=best-effort lets an unreadable queue PPD pass with a note. That is for a local
#     run without the rights to read /etc/cups/ppd, never for CI: a check that can quietly not
#     happen is no evidence that it passed.
#
# cupsd copies the chosen model into /etc/cups/ppd/<queue>.ppd, and its copy_model() in
# scheduler/ipp.c rewrites Default* lines on the way (a new queue's default page size follows the
# server's locale). That is read from the CUPS source, not seen in a diff here, and it is why the
# two files are not compared whole: no rewrite is normalised away. Instead every line of each
# required field must exist in both and be identical, and a field missing from both is a failure
# rather than two empty strings agreeing.
#
#   *ModelName   which model's PPD it is
#   *BRBackend   which printer language the filter will speak
#   *cupsFilter  which filter binary cupsd will run, by absolute path
#
# Exit status: 0 identical, 1 not identical or unreadable, 2 usage error.
set -euo pipefail

if (($# != 2)); then
    echo "usage: $0 <ppd-under-test> <queue's-effective-ppd>" >&2
    exit 2
fi
expected="$1"
effective="$2"
mode="${PPD_IDENTITY:-strict}"

case "$mode" in
    strict | best-effort) ;;
    *)
        echo "PPD_IDENTITY must be 'strict' or 'best-effort', not '$mode'" >&2
        exit 2
        ;;
esac

if [[ ! -r "$expected" ]]; then
    echo "the PPD under test, $expected, is not readable" >&2
    exit 1
fi
if [[ ! -f "$effective" || ! -r "$effective" ]]; then
    if [[ "$mode" == "best-effort" ]]; then
        echo "note: $effective is not readable, so the queue's PPD identity was NOT checked (PPD_IDENTITY=best-effort)"
        exit 0
    fi
    echo "$effective is missing or not readable, so which PPD the queue runs cannot be established" >&2
    echo "(PPD_IDENTITY=best-effort skips this for a local run; CI never does)" >&2
    exit 1
fi

# Every line of a main keyword, with the keyword itself; nothing when it is absent. A PPD line may
# end in CR, which is not part of the value.
field_lines() {
    grep -E "^\\*$1:" "$2" | tr -d '\r' || true
}

failed=0
for field in ModelName BRBackend cupsFilter; do
    want="$(field_lines "$field" "$expected")"
    got="$(field_lines "$field" "$effective")"
    if [[ -z "$want" ]]; then
        echo "the PPD under test has no *$field line" >&2
        failed=1
    fi
    if [[ -z "$got" ]]; then
        echo "the queue's PPD has no *$field line" >&2
        failed=1
    fi
    if [[ -n "$want" && -n "$got" && "$want" != "$got" ]]; then
        echo "the queue is not running the PPD under test: *$field differs" >&2
        while IFS= read -r line; do echo "  expected  $line" >&2; done <<<"$want"
        while IFS= read -r line; do echo "  queue has $line" >&2; done <<<"$got"
        failed=1
    fi
done
if ((failed)); then
    exit 1
fi
echo "the queue's PPD matches the one under test (*ModelName, *BRBackend, *cupsFilter)"
