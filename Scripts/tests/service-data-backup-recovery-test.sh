#!/bin/sh
set -eu

cd "$(dirname "$0")/../.."
FIXTURE_ROOT=${VAELEN_SERVICE_BACKUP_FIXTURE_ROOT:-/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-fixtures}
PACKAGE_OUTPUT=${VAELEN_SERVICE_PACKAGE_OUTPUT:-$FIXTURE_ROOT/packages}
EXTRACTED_ROOT=${VAELEN_SERVICE_BACKUP_EXTRACTED_ROOT:-$FIXTURE_ROOT/extracted}
mkdir -p "$FIXTURE_ROOT"
if [ ! -f "$PACKAGE_OUTPUT/manifest.json" ]; then
    python3 Scripts/build-service-packages.py build --output "$PACKAGE_OUTPUT"
fi
python3 Scripts/build-service-packages.py verify --packages "$PACKAGE_OUTPUT"
python3 - "$PACKAGE_OUTPUT" "$EXTRACTED_ROOT" <<'PY'
import importlib.util
import shutil
import sys
import uuid
from pathlib import Path

driver = Path("Scripts/build-service-packages.py").resolve()
spec = importlib.util.spec_from_file_location("vaelen_service_packages", driver)
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
source = Path(sys.argv[1])
destination = Path(sys.argv[2])
destination.mkdir(parents=True, exist_ok=True)
manifest = module.json.loads((source / "manifest.json").read_text())
by_id = {row["id"]: row for row in manifest["packages"]}
for package_id, executable in (("postgresql-18.6", "postgres"), ("valkey-9.1.2", "valkey-server")):
    target = destination / package_id
    if (target / "bin" / executable).is_file():
        continue
    stage = destination / ("." + package_id + "-" + uuid.uuid4().hex)
    module.extract_archive(source / by_id[package_id]["archive"], stage)
    shutil.move(str(stage / package_id), str(target))
    stage.rmdir()
PY
swift build --product val --skip-update --disable-automatic-resolution
EVIDENCE="$FIXTURE_ROOT/service-data-backup-$(date +%Y%m%d-%H%M%S).log"
printf 'package_output=%s\nextracted_root=%s\n' "$PACKAGE_OUTPUT" "$EXTRACTED_ROOT" > "$EVIDENCE"
VAELEN_SERVICE_BACKUP_EVIDENCE="$EVIDENCE" \
VAELEN_VAL_EXECUTABLE="$PWD/.build/debug/val" \
VAELEN_TEST_POSTGRESQL_PACKAGE_ROOT="$EXTRACTED_ROOT/postgresql-18.6" \
VAELEN_TEST_VALKEY_PACKAGE_ROOT="$EXTRACTED_ROOT/valkey-9.1.2" \
Scripts/test.sh --skip-update --disable-automatic-resolution --filter ServiceDataBackupEndToEndTests
printf 'Evidence: %s\n' "$EVIDENCE"
