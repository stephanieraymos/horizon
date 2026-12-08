# Phase 6: iPhone Duo

**Repo:** horizon + popcorn
**Tickets:** horizon#4, #8, #9, popcorn#32

## Order and approach
Read Cowork iPhone-Duo-Plan.md first. Audit hits (#8), readiness (#4), optimization (#9), remaining toolbar buttons (popcorn#32).

## Done when
- Every acceptance criterion in each issue body is checked against a build, test, query or screenshot.
- Duo simulator screenshots, one driver at a time. All four stay open for her device.
- Code review passed, committed, pushed; PLAN.md updated.

## Results
- Editors opened from Home, Countdowns and Plans survive a fold (ShellContinuity); pushed screens kept; sidebar tap resets them.
- Tabletop trip layout, adaptive Memories grid, word labels on toolbar/sheet buttons (both apps), 27.2 simulator launch crash fixed.
- Evidence: iOS + Mac builds, 210 tests (1 skipped) on iOS 27.0, two fold repros on the Duo 27.1 simulator.
- Not seen running: tabletop, popcorn after the label change, iPad/Mac labels. Map did not resolve on the Duo simulator.
