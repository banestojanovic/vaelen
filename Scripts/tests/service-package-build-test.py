#!/usr/bin/env python3
import importlib.util
import io
import json
import os
import sys
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from pathlib import Path

DRIVER = Path(__file__).resolve().parents[1] / "build-service-packages.py"
SPEC = importlib.util.spec_from_file_location("service_packages", DRIVER)
service_packages = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = service_packages
SPEC.loader.exec_module(service_packages)


class PackageDriverTests(unittest.TestCase):
    def test_release_build_disables_variable_debug_metadata(self):
        self.assertIn("--prefix=/vaelen-build/pg-install", service_packages.LOCK_DATA["recipes"]["postgresql"])
        self.assertIn("DESTDIR=$BUILD_ROOT/pg-dest", service_packages.LOCK_DATA["recipes"]["postgresql"])
        self.assertIn("--disable-debug", service_packages.LOCK_DATA["recipes"]["postgresql"])
        self.assertIn("DEBUG=", service_packages.LOCK_DATA["recipes"]["valkey"])
        self.assertIn("-ffile-prefix-map=$BUILD_ROOT=/vaelen-build", service_packages.LOCK_DATA["recipes"]["postgresql"])
        self.assertIn("-ffile-prefix-map=$BUILD_ROOT=/vaelen-build", service_packages.LOCK_DATA["recipes"]["valkey"])
        self.assertIn("-ffile-prefix-map=$BUILD_ROOT_REAL=/vaelen-build", service_packages.LOCK_DATA["recipes"]["postgresql"])
        self.assertIn("-ffile-prefix-map=$BUILD_ROOT_REAL=/vaelen-build", service_packages.LOCK_DATA["recipes"]["valkey"])
        self.assertIn("-Wl,-oso_prefix,$BUILD_ROOT_REAL", service_packages.LOCK_DATA["recipes"]["postgresql"])
        self.assertIn("-Wl,-oso_prefix,$BUILD_ROOT_REAL", service_packages.LOCK_DATA["recipes"]["valkey"])
        self.assertEqual("1", service_packages.clean_environment("/sdk", Path("/tmp/build"))["ZERO_AR_DATE"])
        env = service_packages.clean_environment("/sdk", Path("/tmp/unique-build-root"))
        self.assertIn("-ffile-prefix-map=/tmp/unique-build-root=/vaelen-build", env["CFLAGS"])
        stable_flags = service_packages.normalize_build_paths(env["CFLAGS"], Path("/tmp/unique-build-root"))
        self.assertNotIn("/tmp/unique-build-root", stable_flags)
        self.assertIn("$BUILD_ROOT_REAL", stable_flags)

    def test_build_workspace_uses_same_path_and_cleans_only_its_own_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "canonical-build"
            for _ in range(2):
                with service_packages.stable_build_workspace(root) as workspace:
                    self.assertEqual(root, workspace)
                    self.assertTrue(workspace.is_dir())
                self.assertFalse(root.exists())

    def test_build_workspace_preserves_preexisting_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "existing-build"
            root.mkdir()
            marker = root / "keep"
            marker.write_text("unowned")
            with self.assertRaisesRegex(RuntimeError, "already exists"):
                with service_packages.stable_build_workspace(root):
                    self.fail("preexisting build workspace was accepted")
            self.assertEqual("unowned", marker.read_text())

    def test_postgresql_runtime_allowlist_excludes_pg_config(self):
        self.assertNotIn("pg_config", service_packages.POSTGRES_BINARIES)

    def test_postgresql_notice_inventory_includes_regex_redistribution_terms(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pg_source = root / "postgresql"
            icu_source = root / "icu"
            regex_notice = pg_source / "src/backend/regex/COPYRIGHT"
            regex_notice.parent.mkdir(parents=True)
            regex_notice.write_text("Tcl redistribution terms")
            (pg_source / "COPYRIGHT").write_text("PostgreSQL license")
            (icu_source).mkdir()
            (icu_source / "LICENSE").write_text("ICU license")
            payload = root / "payload"
            records = []
            for item in service_packages.notice_inputs("postgresql-18.6", pg_source, pg_source, icu_source):
                component, source, filename, *destination = item
                records.append(service_packages.notice(source, payload, component, filename, destination[0] if destination else None))
            regex_record = next(record for record in records if record["source_path"] == "src/backend/regex/COPYRIGHT")
            copied_notice = payload / regex_record["package_path"]
            self.assertEqual("notices/postgresql/regex-COPYRIGHT", regex_record["package_path"])
            self.assertEqual(regex_notice.read_bytes(), copied_notice.read_bytes())
            self.assertEqual(service_packages.digest(copied_notice), regex_record["sha256"])

    def test_source_cache_rechecks_digest(self):
        with tempfile.TemporaryDirectory() as temporary:
            cache = Path(temporary)
            pin = service_packages.PINS["valkey"]
            path = cache / pin.sha256
            path.write_bytes(b"corrupt")
            with self.assertRaisesRegex(ValueError, "digest"):
                service_packages.acquire_source(pin, cache, offline=True)

    def test_valkey_notices_cover_linked_server_cli_and_referenced_objects(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "valkey-9.1.2"
            src = source / "src"
            src.mkdir(parents=True)
            (src / "Makefile").write_text(
                "ENGINE_TRACE_OBJ = \\\n trace/trace.o \\\n trace/trace_aof.o\n"
                "ENGINE_SERVER_OBJ = \\\n server.o \\\n zmalloc.o\n"
                "ENGINE_SERVER_OBJ+=$(ENGINE_TRACE_OBJ)\n"
                "ENGINE_CLI_OBJ = \\\n cli.o \\\n crc64.o \\\n common.o\n"
            )
            files = {
                "server.c": "/* Copyright (c) Server Author. Redistribution and use are permitted. */\n",
                "trace/trace.c": "// SPDX-License-Identifier: BSD-2-Clause\n// Copyright (c) Trace Author.\n",
                "trace/trace_aof.c": "/* Copyright (c) Shared Author. Permission is hereby granted. */\n",
                "zmalloc.c": "/* Released under the following CC attribution license. https://creativecommons.org/licenses/by/3.0/ */\n",
                "cli.c": "/* Copyright (c) CLI Author. MIT License. */\n",
                "crc64.c": "/* LICENSE ON GENERATED CODE. The MIT License applies to this source. */\n",
                "common.c": "/* Copyright (c) Shared Author. Permission is hereby granted. */\n",
                "unlinked.c": "/* Copyright (c) Unlinked Author. */\n",
            }
            for relative, contents in files.items():
                path = src / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(contents)
            first_root, second_root = root / "first", root / "second"
            first = service_packages.valkey_core_source_notices(source, first_root)
            second = service_packages.valkey_core_source_notices(source, second_root)
            first_data = (first_root / first["package_path"]).read_bytes()
            second_data = (second_root / second["package_path"]).read_bytes()
            self.assertEqual(first_data, second_data)
            self.assertEqual(first["sha256"], second["sha256"])
            self.assertIn("server.c", first_data.decode())
            self.assertIn("trace/trace_aof.c", first_data.decode())
            self.assertIn("cli.c", first_data.decode())
            self.assertIn("trace/trace.c", first_data.decode())
            self.assertIn("zmalloc.c", first_data.decode())
            self.assertIn("following CC attribution license", first_data.decode())
            self.assertIn("crc64.c", first_data.decode())
            self.assertIn("LICENSE ON GENERATED CODE", first_data.decode())
            self.assertNotIn("\n//creativecommons.org", first_data.decode())
            self.assertNotIn("unlinked.c", first_data.decode())
            self.assertEqual(1, first_data.decode().count("Shared Author"))

            valid_makefile = (src / "Makefile").read_text()
            malformed_makefiles = [
                valid_makefile.replace("ENGINE_CLI_OBJ = " + chr(92), "UNRELATED_OBJ = " + chr(92)),
                valid_makefile.replace("ENGINE_SERVER_OBJ+=$(ENGINE_TRACE_OBJ)", "ENGINE_SERVER_OBJ+=$(MISSING_TRACE_OBJ)"),
            ]
            for index, contents in enumerate(malformed_makefiles):
                with self.subTest(malformed=index):
                    (src / "Makefile").write_text(contents)
                    with self.assertRaisesRegex(ValueError, "Valkey object list"):
                        service_packages.valkey_core_source_notices(source, root / f"malformed-{index}")

    def test_command_failure_retains_a_unique_log(self):
        with tempfile.TemporaryDirectory() as temporary:
            log = Path(temporary) / "build.log"
            log.write_text("failure details")
            retained = Path(temporary) / "failure-unique.log"

            def create_retained_file(**_):
                return os.open(retained, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), str(retained)

            with patch.object(service_packages.tempfile, "mkstemp", side_effect=create_retained_file), patch.object(
                service_packages.subprocess, "run", return_value=SimpleNamespace(returncode=1)
            ), self.assertRaisesRegex(RuntimeError, "full log") as failure:
                service_packages.run(["failing-command"], temporary, {}, log)
            self.assertIn(str(retained), str(failure.exception))
            self.assertEqual("failure details", retained.read_text())

    def test_postgresql_socket_directory_is_removed_when_initdb_fails(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            package = root / "package"
            (package / "bin").mkdir(parents=True)
            scratch = root / "scratch"
            scratch.mkdir()
            socket_dir = root / "socket"
            socket_dir.mkdir()
            with patch.object(service_packages.tempfile, "mkdtemp", return_value=str(socket_dir)), patch.object(
                service_packages, "run", side_effect=RuntimeError("initdb failed")
            ), self.assertRaisesRegex(RuntimeError, "initdb failed"):
                service_packages.smoke_package(package, "postgresql-18.6", scratch, {}, root / "smoke.log")
            self.assertFalse(socket_dir.exists())

    def test_extraction_rejects_traversal_and_escaping_links(self):
        for name, kind, link in [("../escape", tarfile.REGTYPE, ""), ("root/link", tarfile.SYMTYPE, "../../escape")]:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                archive = Path(temporary) / "hostile.tar"
                with tarfile.open(archive, "w") as tar:
                    item = tarfile.TarInfo(name)
                    item.type = kind
                    item.linkname = link
                    item.size = 1 if kind == tarfile.REGTYPE else 0
                    tar.addfile(item, io.BytesIO(b"x") if item.size else None)
                with self.assertRaises(ValueError):
                    service_packages.extract_archive(archive, Path(temporary) / "out")

    def test_archive_encoding_is_deterministic(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "payload"
            root.mkdir()
            (root / "bin").mkdir()
            (root / "bin/tool").write_bytes(b"hello")
            one, two = Path(temporary) / "one.tar.gz", Path(temporary) / "two.tar.gz"
            records = service_packages.inventory_tree(root)
            service_packages.write_archive(root, one, "example", 0)
            service_packages.write_archive(root, two, "example", 0)
            self.assertEqual(one.read_bytes(), two.read_bytes())
            self.assertEqual(records, service_packages.inventory_tree(root))

    def test_manifest_verification_rejects_archive_tampering(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            package = root / "package"
            package.mkdir()
            (package / "bin").mkdir()
            (package / "bin/tool").write_bytes(b"hello")
            archive = root / "package.tar.gz"
            service_packages.write_archive(package, archive, "example", 0)
            second = root / "second.tar.gz"
            second_payload = root / "second"
            second_payload.mkdir()
            (second_payload / "bin").mkdir()
            (second_payload / "bin/tool").write_bytes(b"world")
            service_packages.write_archive(second_payload, second, "valkey-9.1.2", 0)
            service_packages.write_archive(package, archive, "postgresql-18.6", 0)
            manifest = service_packages.make_manifest([
                service_packages.package_record("postgresql-18.6", archive, package, {}),
                service_packages.package_record("valkey-9.1.2", second, second_payload, {}),
            ])
            manifest["packages"][0]["archive"] = "postgresql-18.6-macos14-arm64.tar.gz"
            manifest["packages"][1]["archive"] = "valkey-9.1.2-macos14-arm64.tar.gz"
            manifest["packages"][0]["files"] = service_packages.inventory_tree(package)
            archive.rename(root / manifest["packages"][0]["archive"])
            second.rename(root / manifest["packages"][1]["archive"])
            archive = root / manifest["packages"][0]["archive"]
            (root / "manifest.json").write_text(json.dumps(manifest))
            with patch.object(service_packages, "smoke_package"):
                service_packages.verify_directory(root)
            archive.write_bytes(archive.read_bytes() + b"x")
            with self.assertRaises(ValueError):
                with patch.object(service_packages, "smoke_package"):
                    service_packages.verify_directory(root)

    def test_verifier_rejects_archive_members_outside_expected_package_root(self):
        for extra_name, extra_type in [("stray.txt", tarfile.REGTYPE), ("second-package", tarfile.DIRTYPE)]:
            with self.subTest(extra_name=extra_name), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                package = root / "postgresql-18.6"
                package.mkdir()
                (package / "bin").mkdir()
                (package / "bin/tool").write_bytes(b"hello")
                archive = root / "postgresql.tar.gz"
                with tarfile.open(archive, "w:gz") as tar:
                    tar.add(package, arcname="postgresql-18.6")
                    extra = tarfile.TarInfo(extra_name)
                    extra.type = extra_type
                    if extra_type == tarfile.REGTYPE:
                        extra.size = 1
                        tar.addfile(extra, io.BytesIO(b"x"))
                    else:
                        tar.addfile(extra)

                second = root / "valkey-9.1.2"
                second.mkdir()
                (second / "bin").mkdir()
                (second / "bin/tool").write_bytes(b"world")
                second_archive = root / "valkey.tar.gz"
                service_packages.write_archive(second, second_archive, "valkey-9.1.2", 0)
                manifest = service_packages.make_manifest([
                    service_packages.package_record("postgresql-18.6", archive, package, {}),
                    service_packages.package_record("valkey-9.1.2", second_archive, second, {}),
                ])
                manifest["packages"][0]["archive"] = archive.name
                manifest["packages"][1]["archive"] = second_archive.name
                (root / "manifest.json").write_text(json.dumps(manifest))
                with self.assertRaisesRegex(ValueError, "archive contains member outside expected package root"):
                    with patch.object(service_packages, "smoke_package"):
                        service_packages.verify_directory(root)

    def test_manifest_records_per_package_repeatability_state(self):
        manifest = service_packages.make_manifest([])
        self.assertEqual({"postgresql-18.6": "verified", "valkey-9.1.2": "verified"}, manifest["same_host_repeatability"])

    def test_verifier_rejects_symlink_manifest_and_duplicate_packages(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            external = root / "external.json"
            external.write_text("{}")
            (root / "manifest.json").symlink_to(external)
            with self.assertRaisesRegex(ValueError, "regular file"):
                service_packages.verify_directory(root)
            (root / "manifest.json").unlink()
            manifest = {"schema_version": 1, "packages": [{"id": "postgresql-18.6"}, {"id": "postgresql-18.6"}]}
            (root / "manifest.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(ValueError, "incomplete"):
                service_packages.verify_directory(root)

    def test_verifier_rejects_symlink_archive(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            target = root / "external.tar.gz"
            target.write_bytes(b"archive")
            archive = root / "postgresql-18.6-macos14-arm64.tar.gz"
            archive.symlink_to(target)
            (root / "manifest.json").write_text(json.dumps({
                "schema_version": 1,
                "same_host_repeatability": {"postgresql-18.6": "verified", "valkey-9.1.2": "verified"},
                "packages": [
                    {"id": "postgresql-18.6", "archive": archive.name, "archive_sha256": "0" * 64, "archive_size": 7},
                    {"id": "valkey-9.1.2", "archive": "valkey-9.1.2-macos14-arm64.tar.gz", "archive_sha256": "0" * 64, "archive_size": 0},
                ],
            }))
            with self.assertRaisesRegex(ValueError, "digest or size mismatch"):
                service_packages.verify_directory(root)


if __name__ == "__main__":
    unittest.main()
