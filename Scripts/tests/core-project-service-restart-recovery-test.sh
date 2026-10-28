#!/bin/sh
set -eu

cd "$(dirname "$0")/../.."
export PYTHONDONTWRITEBYTECODE=1
PACKAGE_OUTPUT=${VAELEN_SERVICE_PACKAGE_OUTPUT:-/private/tmp/vaelen-service-package-acceptance-20261027/packages}
PACKAGE_TEMP=$(mktemp -d /private/tmp/vcpr-package.XXXXXX)
SUPPORT_ROOT="$PACKAGE_TEMP/support"
EVIDENCE=$(mktemp -d /private/tmp/vaelen-core-process-restart-evidence.XXXXXX)
cleanup() {
    status=$?
    if [ "$status" -eq 0 ] && [ -f "$EVIDENCE/cleanup.record" ] && grep -q 'exited=true services_stopped=true claims=4 fixture_removed=true' "$EVIDENCE/cleanup.record"; then
        rm -rf "$PACKAGE_TEMP"
    else
        echo "Fixture preserved at $PACKAGE_TEMP" >&2
    fi
    echo "Evidence retained at $EVIDENCE"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$SUPPORT_ROOT"
printf '%s\n' "python3 Scripts/build-service-packages.py verify --packages $PACKAGE_OUTPUT" "swift build --product vaelend --skip-update --disable-automatic-resolution" "swift build --product val --skip-update --disable-automatic-resolution" > "$EVIDENCE/commands.txt"
python3 - "$HOME/Library/Application Support/Vaelen/packages" <<'PY'
import socket, sys
from pathlib import Path
root = Path(sys.argv[1])
for rel, version in (("mysql/8.4.11", "8.4.11"), ("mailpit/1.31.1", "1.31.1")):
    package = root / rel
    if not package.is_dir() or not (package / ".vaelen-package.json").is_file():
        raise SystemExit(f"required installed package metadata is missing: {package}")
for port in (3306, 1025, 8025, 11025, 18025):
    sock = socket.socket()
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind(("127.0.0.1", port))
    except OSError as exc:
        raise SystemExit(f"required loopback port {port} is occupied; no listener was signaled: {exc}")
    finally:
        sock.close()
print("installed_mysql=8.4.11 installed_mailpit=1.31.1 required_ports=3306,1025,8025,11025,18025_free;mailpit_core_default=11025,18025")
PY
python3 Scripts/build-service-packages.py verify --packages "$PACKAGE_OUTPUT" > "$EVIDENCE/package-verifier.log" 2>&1
swift build --product vaelend --skip-update --disable-automatic-resolution > "$EVIDENCE/build-core.log" 2>&1
swift build --product val --skip-update --disable-automatic-resolution > "$EVIDENCE/build-val.log" 2>&1
CORE="$PWD/.build/debug/vaelend"
VAL="$PWD/.build/debug/val"
[ -x "$CORE" ] || { echo "actual vaelend executable is missing: $CORE" >&2; exit 1; }
[ -x "$VAL" ] || { echo "actual val executable is missing: $VAL" >&2; exit 1; }
python3 - "$PACKAGE_OUTPUT" "$SUPPORT_ROOT" <<'PY'
import importlib.util
import json
import sys
from pathlib import Path

repo = Path.cwd()
spec = importlib.util.spec_from_file_location("vaelen_service_packages", repo / "Scripts/build-service-packages.py")
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
source, support = Path(sys.argv[1]), Path(sys.argv[2])
manifest = json.loads((source / "manifest.json").read_text())
for package_id, family, version in (("postgresql-18.6", "postgresql", "postgresql-18.6"), ("valkey-9.1.2", "valkey", "valkey-9.1.2")):
    package = next(row for row in manifest["packages"] if row["id"] == package_id)
    target = support / "packages" / family / version
    target.parent.mkdir(parents=True, exist_ok=True)
    module.extract_archive(source / package["archive"], target.parent / f".{version}.extract")
    extracted = target.parent / f".{version}.extract" / package_id
    extracted.rename(target)
    print(f"verified_package_root={target}")
PY
python3 - "$HOME/Library/Application Support/Vaelen/packages" "$SUPPORT_ROOT" <<'PY'
import json, shutil, sys
from pathlib import Path
source, support = Path(sys.argv[1]), Path(sys.argv[2])
def swift_standardized(path):
    value = str(path)
    return value.replace("/private/tmp/", "/tmp/", 1) if value.startswith("/private/tmp/") else value
for family, version in (("mysql", "8.4.11"), ("mailpit", "1.31.1")):
    src = source / family / version
    dst = support / "packages" / family / version
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src, dst, symlinks=True)
    metadata = dst / ".vaelen-package.json"
    metadata.chmod(0o644)
    row = json.loads(metadata.read_text())
    package_path = swift_standardized(dst)
    if family == "mysql":
        row["packagePath"] = package_path
        for key, binary in (("clientPath", "bin/mysql"), ("serverPath", "bin/mysqld"), ("adminPath", "bin/mysqladmin")):
            row[key] = package_path + "/" + binary
    else:
        row["packagePath"] = package_path
        row["executablePath"] = package_path + "/mailpit"
    metadata.write_text(json.dumps(row, separators=(",", ":")))
    print(f"copied_installed_package={family}-{version} source={src} target={dst} metadata_paths_rewritten=true")
PY
printf '%s\n' "VAELEN_RESTART_FIXTURE_ROOT=$SUPPORT_ROOT VAELEN_SERVICE_RECOVERY_EVIDENCE=$EVIDENCE VAELEN_CORE_EXECUTABLE=$CORE VAELEN_VAL_EXECUTABLE=$VAL Scripts/test.sh --skip-update --disable-automatic-resolution --filter testActualCoreProcessRestartRecoversAllProjectServicesThroughVal" >> "$EVIDENCE/commands.txt"
if env -u VAELEN_TEST_SUPPORT_ROOT_ENABLED -u VAELEN_TEST_SUPPORT_ROOT \
   VAELEN_RESTART_FIXTURE_ROOT="$SUPPORT_ROOT" \
   VAELEN_SERVICE_RECOVERY_EVIDENCE="$EVIDENCE" \
   VAELEN_CORE_EXECUTABLE="$CORE" \
   VAELEN_VAL_EXECUTABLE="$VAL" \
   Scripts/test.sh --skip-update --disable-automatic-resolution --filter testActualCoreProcessRestartRecoversAllProjectServicesThroughVal > "$EVIDENCE/process-restart-test.log" 2>&1; then
    cat "$EVIDENCE/process-restart-test.log"
else
    cat "$EVIDENCE/process-restart-test.log"
    exit 1
fi
python3 - "$EVIDENCE" <<'PY'
import re
import sys
from pathlib import Path
root = Path(sys.argv[1])
for kind in ("postgresql", "valkey", "mysql", "mailpit"):
    path = root / f"process-{kind}.record"
    assert path.is_file(), f"missing actual process restart evidence for {kind}"
    fields = dict(re.findall(r"([A-Za-z]+)=([^ ]+)", path.read_text().splitlines()[0]))
    assert fields.get("kind") == kind and fields.get("claim") == "project-only" and fields.get("health") == "healthy"
    assert fields.get("oldServicePID") != fields.get("recoveredPID")
    assert fields.get("firstCorePID") != fields.get("secondCorePID")
    expected = {"postgresql": "postgresql-18.6", "valkey": "valkey-9.1.2", "mysql": "mysql-8.4.11", "mailpit": "mailpit-1.31.1"}[kind]
    binary = {"postgresql": "/bin/postgres", "valkey": "/bin/valkey-server", "mysql": "/bin/mysqld", "mailpit": "/mailpit"}[kind]
    assert fields.get("package") == expected
    assert fields.get("serviceExecutable", "").endswith(binary)
    assert int(fields.get("port", "0")) in range(1, 65536)
    assert fields.get("socket", "").endswith("/runtime/sockets/core.sock")
    assert fields.get("alias") == {"postgresql": "database", "valkey": "cache", "mysql": "mysql", "mailpit": "mail"}[kind]
    assert fields.get("instance") == {"postgresql": "primary", "valkey": "cache", "mysql": "default", "mailpit": "default"}[kind]
    assert fields.get("coreExecutable", "").endswith("/vaelend") and Path(fields["coreExecutable"]).is_file()
cleanup = root / "cleanup.record"
assert cleanup.is_file() and "exited=true services_stopped=true claims=4 fixture_removed=true" in cleanup.read_text()
assert all("socketIdentity=" in (root / f"process-{kind}.record").read_text() for kind in ("postgresql", "valkey", "mysql", "mailpit"))
network = root / "global-network-state.record"
assert network.is_file() and "resolver_pf=unchanged sha256=" in network.read_text()
print("actual_core_process_restart_records=4 skips=0 cleanup=confirmed")
PY
printf '%s\n' "Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'StartupRestoresProjectClaimedServicesAndSurfacesPerInstanceFailure|ProjectUnlinkWaitsForStartupServiceRecoveryToFinish|ProjectPHPMutationWaitsForStartupServiceRecovery|testMutationWaitingOnRecoveryIsRejectedAfterShutdownBegins'" >> "$EVIDENCE/commands.txt"
if Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'StartupRestoresProjectClaimedServicesAndSurfacesPerInstanceFailure|ProjectUnlinkWaitsForStartupServiceRecoveryToFinish|ProjectPHPMutationWaitsForStartupServiceRecovery|testMutationWaitingOnRecoveryIsRejectedAfterShutdownBegins' > "$EVIDENCE/existing-recovery-tests.log" 2>&1; then
    cat "$EVIDENCE/existing-recovery-tests.log"
else
    cat "$EVIDENCE/existing-recovery-tests.log"
    exit 1
fi
