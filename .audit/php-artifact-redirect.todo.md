# PHP artifact redirect allowlist fix

- [x] Reproduce it yourself on the matching surface via the control skill (Non-negotiables), even when a debug or instrumentation protocol says to ask the user to reproduce. Ask the user only with a stated, specific reason the control surface cannot reach the target, and only after driving it as far as it goes. If it won't reproduce directly, synthesize the trigger, tighten conditions, or instrument until it fires.
- [x] Binary-search the cause. Form the candidate hypotheses, then rule them out until one survives. Seed them with `how` over the affected subsystem and the **why** skill for regression history. Each pass, take the split that cuts the most remaining problem space, get runtime evidence, eliminate. When program state is unclear, add instrumentation or logging and read it as the code runs. Don't guess. Drive a long or stubborn hunt with Cursor's `/loop` command. Confirm the surviving *mechanism* with runtime evidence before the step-3 architect/interrogate fan-out.
- [x] Plan the fix. If it crosses a function boundary, `architect` first. Delegate implementation to a subagent using your configured bug-fix model (default `grok-4.7-xhigh-fast`) with a specific scope.
- [x] Verify on the same surface. The original repro now passes. "Inconclusive" or wrong-surface is not a pass. Flag it. Unit tests show branch behavior, not bug absence.
- [x] Stage the commits so the failing repro lands before the fix in git history. See the **tdd** skill for the failing-test-first cadence when the test has a cheap local test path. Skip it when the test would be expensive, integration-heavy, or unclear.
- [ ] Run **Opening a PR**.
  - skip: The user asked for autonomous local work without pushing; no PR was requested.

## Evidence

- Runtime repro: isolated `URLSession` + `URLProtocol` returned a response from `outside.invalid` after starting at `allowed.invalid`; Vaelen's artifact delegate does not implement the redirect callback.
- Apple Foundation documents the callback as the point where the delegate can refuse a redirect.
- User surface: the installed app now advertises PHP 8.4.27 and offers the update action. No update was started.

## Final verification

- `Scripts/test.sh --filter 'PHPProviderDiscoveryTests/testArtifactRedirect'` failed on the unguarded baseline, then passed after the fix.
- 2026-10-28 canonical-checkout rerun: `Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'PHPProviderDiscoveryTests/testArtifactRedirect|PHPProviderDiscoveryTests/testProviderMetadataRedirect'` passed. Review found no remaining artifact or metadata redirect gap and no source changes were needed.
- Full `PHPProviderDiscoveryTests` remained limited by two absent provider-cache packages (8.4.23 and 8.4.24); two other tests skipped as expected.
- One fresh Sol security reviewer found no actionable issues. Model-family diversity is reduced because implementation and review were both Sol.
- The signed user-owned app at `~/Applications/Vaelen.app` remains open and shows the PHP 8.4.27 security release and update action. The update action was not triggered.
- Commits on `dev`: `9710bb8` (failing regression tests), then `984b130` (fix). Nothing was pushed.
