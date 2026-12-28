#!/bin/bash
# On the hosted runner exercise the same environment reset as sudo make.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck disable=SC2016
check='
    test "$(id -u)" != 0 &&
    test "$DRY_RUN" = 1 &&
    test "$DEVELOPER_DIR" = "/Example Xcode.app/Contents/Developer" &&
    test "$CODESIGN_IDENTITY" = "Example missing identity"
'
for prefix in '' sudo; do
    $prefix env DRY_RUN=1 DEVELOPER_DIR="/Example Xcode.app/Contents/Developer" \
        CODESIGN_IDENTITY="Example missing identity" scripts/as-user.sh /bin/bash -c "$check"
done
sudo env -u DEVELOPER_DIR -u CODESIGN_IDENTITY scripts/as-user.sh /bin/bash -c \
    'test -z "${DEVELOPER_DIR+x}" && test -z "${CODESIGN_IDENTITY+x}"'
if sudo make install DRY_RUN=1 CODESIGN_IDENTITY='Example missing identity'; then
    echo "A missing signing identity must stop the install" >&2
    exit 1
fi
