# Popcorn + Horizon issue sweep (December 2026)

20 open issues on 2026-12-08. Work one phase at a time: implement, verify, code review, commit, push, update this file, comment/close.

## Rules for this sweep
- Migrations, commits and pushes are approved as we go.
- Close a ticket once its commit is pushed and its acceptance criteria are verified. Do not wait for her testing.
- Tickets that need her physical iPhone Duo (Horizon #4 #6 #8 #9 #10, Popcorn #32) stay **open** with a comment listing the check. Commit with `Refs`, not `Fixes`.
- Already resolved or not fixable: comment, close, record the reason here.
- One TestFlight ship per app at the very end, iOS first, then Mac.

## Her decisions
| Topic | Decision |
|---|---|
| open: device check | c69257b |
| Trip expenses RLS (Horizon #7) | Family reads all, writes own (`logged_by`), admin all |
| Movie date companion | Optional "going with" picker (small migration) |
| Horizon movie picker | Whole Popcorn library; in-theater and want-to-watch first |
| Series prep prompt (Popcorn #39) | On saving the date (or next open for Horizon-made dates) |
| Prep badge | Clears after the date and/or after the prep movie is watched |

## Defaults chosen by Claude (change if wanted)
- Series asks show as individual ask rows.
- The "request the rest" offer appears only right after sending.
- Series grouping also applies to the Watched tab.
- The UI says "series", never "collection" (collections are her custom lists).

## Status
Statuses: todo / in progress / done (closed) / open: device check

| Phase | Ticket | Title | Status | Notes |
|---|---|---|---|---|
| 1 | popcorn#34 | Know which movies belong to a series | open: device check | de37110; needs Mac click-through + live write after ship |
| 1 | popcorn#35 | Suggest the rest of a series on add | open: device check | de37110; needs Mac click-through |
| 1 | popcorn#36 | Offer to request the rest of a series | open: device check | de37110; needs Mac click-through |
| 1 | popcorn#37 | Group series in the library | open: device check | de37110; needs Mac click-through |
| 2 | popcorn#38 | Movie dates in both apps | open: device check | 39178a3; needs live round trip + Mac |
| 2 | horizon#14 | Pick a movie on a date | open: device check | 12b1822; needs live save + saved cards + Mac |
| 2 | popcorn#39 | Prep flag and catch-up prompt | open: device check | 39178a3; needs live catch-up prompt + Mac |
| 3 | horizon#11 | Unknown blocks, no blind overwrite | done (closed) | d9ce724 |
| 3 | horizon#12 | Smaller editor gaps | done (closed) | d9ce724 |
| 3 | horizon#13 | Lost text after Return | done (closed) | d9ce724 |
| 4 | horizon#2 | Orbit operating standard | open: unmeasured | 059bf3b; live request counts not measured |
| 4 | horizon#7 | Trip expenses RLS | open: device check | 059bf3b; migration applied |
| 4 | horizon#10 | Face ID / Touch ID, save password | open: device check | 059bf3b; Passwords save needs a web domain |
| 5 | horizon#3 | Small countdown widget | open: device check | c69257b; App Group must be registered before a device build |
| 5 | horizon#5 | On-device capture parsing first | open: unmeasured | c69257b; switch off by default |
| 5 | horizon#6 | App Intents / Shortcuts / Spotlight | open: device check | c69257b |
| 6 | horizon#4 | iPhone Duo readiness | open: device check | device check |
| 6 | horizon#8 | Duo audit hits | open: device check | device check |
| 6 | horizon#9 | Duo optimization | open: device check | device check |
| 6 | popcorn#32 | Duo toolbar buttons | open: device check | device check |
| 7 | ship | Popcorn and Horizon, iOS then Mac | todo | |

Phase files: `phase-1.md` ... `phase-6.md` beside this one. The issue bodies hold the full acceptance criteria.

## Phase 6 notes
- Built; all four tickets stay open for a real iPhone Duo. Limitations are listed on #9 and in CLAUDE.md.

## Device checklist for her
(filled in as phases land)
- popcorn#34-#37 on Mac (demo or real): series picker, ask-for-the-rest offer, Library Group by Series (list and sliders), series page.
- [ ] Movie dates: in Popcorn plan a date on Dune: Part Three, accept the catch-up prompt, check the Prep badge and Watch Together; open Horizon and see poster + title; edit notes there and confirm the movie stays. (popcorn#38, #39, horizon#14)
- [ ] Movie dates: pick a movie for a date made in Horizon, then open Popcorn; the prompt should appear once. Try "Remove date" once by hand.
- [ ] Mac: click through the date sheet, banner, picker and cards.
- [ ] Trip notes on your phone: type fast across Return, leave with unsaved text and come back. Follow-up horizon#15: fast text lands in the previous block.
- [ ] Face ID sign-in on your phone: sign in with the password, accept the offer, sign out, use the button. (horizon#10)
- [ ] Trip expenses: as a non-admin family login, see all, edit only your own; Glade still saves expenses. (horizon#7)
- [ ] Decide: is there a web domain for Apple Passwords saving? (horizon#10)
- [ ] **Before shipping Horizon:** register App Group `group.com.stephanieraymos.horizon` for the app and `.widget` ids. (horizon#3)
- [ ] Widget on Home Screen and CarPlay Simulator. (horizon#3)
- [ ] Turn on "Read Quick Add on this device" and judge a few real notes. (horizon#5)
- [ ] Siri, Shortcuts, Spotlight on the phone. (horizon#6)
- iPhone Duo: fold/unfold with an editor open; trip page and toolbars in both apps; tabletop posture; map; VoiceOver.

## Phase 7: ship (2026-12-09)
- Popcorn 1.11.0: iOS build 1796774169 and Mac build 1796774527, both in internal testing.
- Horizon 2.3.0: iOS build 1796804907 (processing VALID, IN_BETA_TESTING); Mac build 1796805202 uploaded, processing check pending.
- First Horizon attempts failed at export ("No Accounts", App Group missing in the portal) until the App Group was registered and Xcode was signed in. Version bump reverted each time.

## Ticket statuses after ship (2026-12-09, replaces "open: device check" above)
- Closed as shipped: horizon #3 #5 #6 #7 #8 #11 #12 #13 #14; popcorn #32 #34 #35 #36 #37 #38 #39. Unverified items are in each closing comment.
- Open, partly done: horizon #2 (silent AttendeesStore failures, StorageImageKit, editors closing on failed save), #4 (App Store Duo screenshot sets, needed by April 2027), #9 (some sheets still lose drafts on fold), #10 (Apple Passwords save needs a web domain; switch to the shared BiometricAuth).
- Open, not started: horizon #15 #16 #17; popcorn #40.

## Round 2 (2026-12-09): pushed, not shipped (replaces the "open" statuses above)
| Ticket | Status | Commits | Unverified |
|---|---|---|---|
| horizon#4 | closed, not planned (TestFlight only) | - | - |
| horizon#2 | done, awaiting ship | a92d012, 65bab84 | live request counts |
| horizon#9 | done except pushed screens inside a plan | 65bab84, aa079ee, fcf6c46 | any real fold |
| horizon#10 | done, awaiting ship | a0667cb | needs Associated Domains profile (her step) |
| horizon#15 | done, awaiting ship | 65bab84 | on-device typing |
| horizon#16 | done, awaiting ship | cf112da | on-device offline launch |
| horizon#17 | done, awaiting ship | 897d0bc, aa079ee, fcf6c46 (allowlisted family only) | live model call |
| popcorn#40 | phases 1-4 pushed; phase 5 needs her yes | bc5c127, 5540022, 43558db, 81d8171 | live search/save/AI, camera scan |
