# Phase 3: Trip notes editor

**Repo:** horizon
**Tickets:** #11, #12, #13

## Order and approach
1. #11 verify 13a114f against the criteria; close if met.
2. #13 try to reproduce text/runs disagreement; make saving such a block impossible; add a test.
3. #12 fix each listed gap, or close it with a stated reason.

## Done when
- Every acceptance criterion in each issue body is checked against a build, test, query or screenshot.
- HorizonTests pass; iOS and Mac builds.
- Code review passed, committed, pushed; PLAN.md updated.

## Results
Status 2026-12-08: code and tests done, NOT committed. HorizonTests 89/89 pass on the iPhone 17
iOS 27.0 simulator; iOS (generic) and Mac Catalyst builds succeed. Review and simulator verification passed (2026-12-08).

### #11
- The three criteria are covered by the tests in `TripNotesCompatTests` (lossless decode, save guard, conflict).

### #13
- **Item 1 (text and runs disagree after a fast Return):** made impossible to save. `BlockSmartEdit.reconciled`
  runs on every save path (`cleaned`, `saveTripNotes`). Tests: `testEverySavedBlockIsConsistent`,
  `testTheStoreWritesConsistentBlocksEvenWhenHandedInconsistentOnes`.
- **Item 2 (a later Return dropped a tail):** shown to need the inconsistent state from item 1.
  Test: `testReturnOnAnInconsistentBlockDropsTheTailOnlyItsTextHeld`.
- **Item 3 (screenshot: caret wrong, text overwritten):** **not explained.** It was not reproduced.
  - The Return regression found in this phase (below) loses typed words, but it does not move the caret.
- **Regression found and fixed in verification:** with the first diff, typing straight after Return lost words
  (2/2 runs; HEAD kept them).
  - Cause: Return focuses the new block from inside `updateUIView`. The old text view resigns, and UIKit flushes
    the queued keys into it during the SwiftUI update, where binding reads are stale.
  - Two things then went wrong. `runsBinding`'s two-step setter re-read the stale block. `pushModel` recorded that
    stale readback, so `syncFromModel` took it as her own echo and reset the storage.
  - Fix: write once, and record what was written. After the fix, 3/3 simulator runs lost no characters.
  - Tests: `testKeysTypedWhileTheBindingReadsAStaleSnapshotAreKept` and
    `testRunsBindingWritesTextAndRunsTogetherFromAStaleBlock`.
  - The words still land in the OLD block, as at HEAD. Fixing that means deferring the focus out of
    `updateUIView`, as RichBlocks does.

### #12 (body)
- **Interior blank lines dropped:** fixed. Only trailing empty rich blocks are dropped. Tests:
  `testInteriorBlankLinesSurviveAndTrailingOnesAreDropped`, `testAddingAnInteriorBlankLineIsAnEditButATrailingOneIsNot`.
- **Typing mid-link splits the link:** fixed (`RunExtraAttribute.isInsideRun`). Tests:
  `testTypingInsideALinkKeepsItOneLink`, `testTypingAtALinkEdgeStaysOutOfIt`.
- **Explicit JSON null on a modeled key dropped on re-encode:** left on purpose. A null and an absent key mean
  the same thing to both readers, and keeping the null would need per-key presence tracking on every modeled field.
- **No in-place retry on "Notes Can't Be Shown":** fixed with a Try Again button (`loadGate.reopen()` + reload).
  It is safe because nothing is being edited in that state. Test: `testReopenedGateLoadsAgain`.

### #12 (comment 1)
- **A deleted row's coordinator writes late through a stale index binding:** fixed in Horizon (dismantle →
  `detach()`). Test: `testDetachedCoordinatorNeverWritesTheBinding`. RichBlocks 3fcb9d7 still has the gap. That
  is the shared package, so it is out of this phase.
- **Duplicate-block-id dedupe not ported:** ported as `TripNotesSync.uniqueIDs`, and made deterministic so the save
  guard does not see a false conflict. Test: `testDuplicateIDsAreMadeUniqueTheSameWayOnEveryRead`.
- **Timeline and caption fields edit text without runs:** fixed. Both go through `BlockSmartEdit.setPlainText`.
- **About three run conversions per keystroke per visible row:** left. It is a cost, not a correctness bug, and
  nothing slow was measured. Revisit if typing in a long note lags on a device.
- **Re-tap or sidebar remount discards unsaved edits:** fixed. `TripsStore.notesDrafts` holds a per-trip draft with
  its base and token, so the save guard and the conflict alert still apply.
  - Tests: `testDraftsKeepOnlyUnsavedEditsPerTrip`, `testRestoredDraftStillMeetsTheSaveGuard`.
  - Trip notes only. The Notes tab's `fam_notes` editor is a separate code path.
- **Not verified:** swipe-down on the dirty sheet, content swipe-back while dirty (iOS 26+), Mac behaviour, device behaviour.

### #12 (comment 2)
- **(1) A same-text external change is ignored after Return:** fixed. `syncFromModel` skips only when
  `!isLatest && model != pendingPushes.last`. Test: `testValueEqualToTheLatestPushIsAppliedAfterReturnAtTheEnd`.
- **(2) An emoji in a bold heading resets storage every update:** left. It was seen on AppKit only and not measured
  on iOS. Its cost is a storage reset per update, which can move the caret on the Mac. Check it there.
- **(3) A stale value arriving after the latest is treated as external:** left. Telling it apart needs ordering that
  the binding does not carry. Recording written values (above) removed the one path seen producing such a value.
- **(4) The UI test does not reproduce the race:** confirmed. The unit tests above are the guard, plus the
  simulator repro of the Return regression.

### Still unverified
- Her iOS 27 phone, the Mac or Designed-for-iPad build, and the iPhone Duo.
- The draft restore after a real sidebar remount on the iPad or Duo.
- A non-UUID block id is still re-id'd randomly on every decode, so a note containing one gets a false conflict on
  every save. This predates the phase and is not fixed.
- Drafts are not cleared on sign-out or account change.
