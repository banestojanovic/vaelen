# Service data backup and restore

Run the isolated Debug fixture using `VAELEN_SETTINGS_FIXTURE=service-backup` and `VAELEN_SETTINGS_PAGE=services` with `launch-fixture.sh`. Confirm the fixture marker before interacting.

1. Open **Service Data** in the Installed sidebar and confirm the inventory contains the stopped MySQL `default`, stopped manual PostgreSQL `fixture-pg`, recovery-required Valkey `fixture-cache`, stopped manual Valkey `stopped-cache`, project-owned PostgreSQL `project-owned`, and running Valkey `running-cache`.
2. Select MySQL `default` and confirm the exact engine, package, stopped state, and data path. Select `fixture-pg` and confirm its exact identity and manual owner. Create a simulated backup and confirm the proposed bundle path and manifest details.
3. Choose a bundle and verify it. Confirm exact engine, instance, and package identity are displayed with file count, byte count, and SHA-256. The fixture does not access the selected path.
4. Preview restore. Confirm the replacement scope, recovery bundle location, expiration, and stopped-service statement. Open the explicit confirmation and capture its full identity, source path, recovery path, and destructive action. Cancel; do not apply during this review step unless the explicit simulation journey is being checked.
5. For the complete fixture interaction journey, confirm simulated apply and verify the resulting recovery path and stopped state message. Check that no fixture files were written.
6. Select `project-owned` and `running-cache`; backup and restore controls must be disabled with the ownership or running-state reason. `fixture-cache` may show recovery guidance while remaining stopped.

Capture accessibility snapshots and screenshots before/after each major state transition in the run's `ui/` directory. Verify the launch identity with `doctor-fixture.sh` first. These UI actions are fixture-only; they make no Core requests and write no files. Live MySQL backup and restore target only the stopped, unclaimed default instance; Core rejects any non-default MySQL identity.
