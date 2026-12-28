#!/bin/bash
# Keep SwiftPM, PPD generation and signing under the caller's account even
# for "sudo make install". install.sh handles its own privileged copy step.
set -euo pipefail

if (( EUID != 0 )); then
    exec "$@"
fi

if [[ ! "${SUDO_UID:-}" =~ ^[1-9][0-9]*$ ]]; then
    echo "Run make from your normal account. The installer asks for administrator access." >&2
    exit 1
fi

# sudo resets the environment. Preserve a requested dry run across this hop.
exec /usr/bin/sudo -H -u "#$SUDO_UID" -- /usr/bin/env "DRY_RUN=${DRY_RUN:-}" "$@"
