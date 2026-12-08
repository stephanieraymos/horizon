# Phase 5: Platform features

**Repo:** horizon
**Tickets:** #3, #5, #6

## Order and approach
1. #3 WidgetKit small countdown (new target; signing must work for ship).
2. #5 Foundation Models first, parse-capture fallback, eval set.
3. #6 two to four App Intents plus Spotlight entities.

## Done when
- Every acceptance criterion in each issue body is checked against a build, test, query or screenshot.
- Builds including the widget; unit tests. #6 stays open for device check.
- Code review passed, committed, pushed; PLAN.md updated.

## Results
Landed in c69257b, pushed, not shipped. 200 tests (1 skipped), iOS simulator and Mac Catalyst builds.
- Signed device build fails until the App Group is registered. If not done by ship time, switch the widget off.
- Review found and fixed: signed-out message when offline, widget and Spotlight cleared at launch, date edge cases.
- On-device accuracy unmeasured. All three tickets open.
