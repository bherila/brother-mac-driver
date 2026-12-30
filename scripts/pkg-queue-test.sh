#!/bin/bash
# Only a disposable CI runner can safely install and remove a system-wide driver.
set -euo pipefail
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${GITHUB_ACTIONS:-}" == true ]] || {
    echo "Requires a GitHub-hosted runner." >&2
    exit 1
}
driver=/Library/Printers/BrotherOSS
test ! -e "$driver"
sudo installer -pkg "${1:?pass the path to the installer}" -target /
scripts/wait-for-driver.sh present
BUILD_DIR="$driver/bin" CALIBRATION=package MODEL=HL-2140-series PPD_SOURCE=installed scripts/test-queue.sh
"$driver/scripts/uninstall.sh"
test ! -e "$driver"
scripts/wait-for-driver.sh absent
