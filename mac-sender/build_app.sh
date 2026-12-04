#!/bin/bash
# Builds TVExtend.app from the Swift package.
#   ./build_app.sh                    -> ad-hoc signed (fine for your own Mac)
#   SIGN_ID="Apple Development: you@example.com (XXXXXXXXXX)" ./build_app.sh
#                                     -> signed with your certificate (Screen Recording
#                                        permission then survives rebuilds)
set -euo pipefail
cd "$(dirname "$0")"

echo "==> Building (release)…"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
APP="build/TVExtend.app"

echo "==> Creating $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/TVExtend" "$APP/Contents/MacOS/TVExtend"
cp Support/Info.plist "$APP/Contents/Info.plist"

echo "==> Signing"
codesign --force --deep --sign "${SIGN_ID:--}" "$APP"

echo
echo "Done: $(pwd)/$APP"
echo "Run it with:  open \"$APP\""
