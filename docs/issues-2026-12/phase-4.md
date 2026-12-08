# Phase 4: Reliability and access

**Repo:** horizon
**Tickets:** #2, #7, #10

## Order and approach
1. #2 per Resources/orbit-standard.md; measure request counts before and after.
2. #7 migration: read all, write own, admin all; verify as authenticated and anon.
3. #10 biometric sign-in and Passwords save offer (see SupabaseSessionKit).

## Done when
- Every acceptance criterion in each issue body is checked against a build, test, query or screenshot.
- RLS replayed in a rolled-back transaction. #10 stays open for device check.
- Code review passed, committed, pushed; PLAN.md updated.

## Results
Landed in 059bf3b, pushed, not shipped. 140 tests (iOS 27.0), iOS Debug/Release and Mac Catalyst builds.
- Review failed twice; the last fix (alerts in their own window, trip reload refetches) is proven by screenshot and unit tests.
- #2 open: request counts derived from code (about 19 to 11 per cold launch), not measured.
- #7 open: device check. #10 open: device check; Passwords save not wired (needs a web domain).
- Not run: Mac runtime, phone, signed-in failure paths.
