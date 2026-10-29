#!/bin/sh
set -eu

cd "$(dirname "$0")/../.."
PACKAGE_OUTPUT=${VAELEN_SERVICE_PACKAGE_OUTPUT:-/private/tmp/vaelen package output fixed-prefix smoke}
EVIDENCE_DIR=${VAELEN_VALKEY_UPDATE_EVIDENCE_DIR:-artifacts/verification/valkey-update-20261029}
mkdir -p "$EVIDENCE_DIR"
EVIDENCE=$(mktemp "$EVIDENCE_DIR/acceptance.XXXXXX")
PACKAGE_TEMP=$(mktemp -d /private/tmp/vaelen-valkey-package.XXXXXX)
cleanup_package_fixture() {
    status=$?
    if [ "$status" -eq 0 ]; then rm -rf "$PACKAGE_TEMP"; else echo "Valkey package fixture preserved at $PACKAGE_TEMP" >&2; fi
}
trap cleanup_package_fixture EXIT HUP INT TERM

printf 'package_output=%s\n' "$PACKAGE_OUTPUT" > "$EVIDENCE"
shasum -a 256 "$PACKAGE_OUTPUT/valkey-9.1.2-macos14-arm64.tar.gz" "$PACKAGE_OUTPUT/valkey-9.1.3-macos14-arm64.tar.gz" >> "$EVIDENCE"
python3 Scripts/build-service-packages.py verify --packages "$PACKAGE_OUTPUT"
python3 - "$PACKAGE_OUTPUT" "$PACKAGE_TEMP" <<'PY'
import importlib.util
import shutil
import sys
from pathlib import Path

driver = Path("Scripts/build-service-packages.py").resolve()
spec = importlib.util.spec_from_file_location("vaelen_service_packages", driver)
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
source = Path(sys.argv[1])
destination = Path(sys.argv[2]) / "extracted"
destination.mkdir(parents=True)
manifest = module.json.loads((source / "manifest.json").read_text())
packages = {row["id"]: row for row in manifest["packages"]}
for package_id in ("valkey-9.1.2", "valkey-9.1.3"):
    staging = destination / ("." + package_id + "-staging")
    module.extract_archive(source / packages[package_id]["archive"], staging)
    shutil.move(str(staging / package_id), str(destination / package_id))
    staging.rmdir()
PY
PACKAGE_ROOT="$PACKAGE_TEMP/extracted/valkey-9.1.2"
UPDATE_PACKAGE_ROOT="$PACKAGE_TEMP/extracted/valkey-9.1.3"
swift build --product val --skip-update --disable-automatic-resolution >> "$EVIDENCE" 2>&1
VAELEN_VAL_EXECUTABLE="$PWD/.build/debug/val" \
VAELEN_TEST_VALKEY_PACKAGE_ROOT="$PACKAGE_ROOT" \
VAELEN_TEST_VALKEY_UPDATE_PACKAGE_ROOT="$UPDATE_PACKAGE_ROOT" \
Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'ValkeyServiceLifecycleTests|ValkeyServiceLifecycleEndToEndTests' >> "$EVIDENCE" 2>&1
printf 'evidence=%s\n' "$EVIDENCE"
