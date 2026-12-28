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

# Only forward supported overrides. Empty DEVELOPER_DIR differs from an
# unset one, and signing must never silently fall back to ad hoc.
options=("DRY_RUN=${DRY_RUN:-}")
if [[ -n "${DEVELOPER_DIR+x}" ]]; then options+=("DEVELOPER_DIR=$DEVELOPER_DIR"); fi
if [[ -n "${CODESIGN_IDENTITY+x}" ]]; then options+=("CODESIGN_IDENTITY=$CODESIGN_IDENTITY"); fi
exec /usr/bin/sudo -H -u "#$SUDO_UID" -- /usr/bin/env "${options[@]}" "$@"
