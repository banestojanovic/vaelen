#!/bin/sh
set -eu

ROOT="${SRCROOT}/../.."
"$ROOT/Scripts/prepare-bundled-php"
swift build --package-path "$ROOT" --configuration release --product vaelend
swift build --package-path "$ROOT" --configuration release --product val

CORE="$ROOT/.build/release/vaelend"
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/vaelend"
CLI="$ROOT/.build/release/val"
CLI_DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/val"
if [ ! -x "$CORE" ]; then
  echo "error: Vaelen Core build did not produce $CORE" >&2
  exit 1
fi

mkdir -p "$(dirname "$DEST")"
install -m 755 "$CORE" "$DEST"
if [ ! -x "$CLI" ]; then
  echo "error: Release CLI build did not produce $CLI" >&2
  exit 1
fi
install -m 755 "$CLI" "$CLI_DEST"
install -m 644 "$ROOT/Scripts/cli-install-transaction.sh" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/cli-install-transaction.sh"
install -m 755 "$ROOT/Scripts/install-bundled-cli.sh" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/install-bundled-cli.sh"
SIGNING_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
/usr/bin/codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$DEST"
/usr/bin/codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$CLI_DEST"
