# Horizon — trips

**This file is the repo-local layer: build commands and the traps already paid for
in this code. It is loaded automatically. It is NOT the project documentation.**

## Read these before you start, and write back to them as you finish

| Document | Path |
| :-- | :-- |
| Workstation brief — architecture, features, design rules | `Cowork OS/Projects/Horizon/CLAUDE.md` |
| Living status — current state, decisions, backlog | `Cowork OS/Projects/Horizon/MEMORY.md` |
| Plan — phases and rationale, where one exists | `Cowork OS/Projects/Horizon/plan.md` |

**Update MEMORY.md as each piece of work finishes, not at the end of the session.**
An interrupted session takes undocumented work with it, and the next one starts from
a status line that is already wrong. Write the entry the moment a feature lands or a
decision is made, keep `*Last updated:*` current, and correct the workstation
CLAUDE.md whenever it and the code disagree — the code is the truth, the doc is what
the next session reads.

`Cowork OS` = `~/Library/Mobile Documents/com~apple~CloudDocs/Cowork OS`.

## Pending: adopt shared work-day tracking

`work_days` and `leave_allowances` (family Supabase `ihvljgwfslxorxsorzpi`) record
where each day was spent — `studio` / `home` / `day_off` / `weekend` — and, for a day
off, why (`vacation`, `sick`, `holiday`, `bereavement`, `jury_duty`, `unpaid`,
`parental`). One row per `(user_id, date)`, RLS-scoped to the owner, with `hours` (8 = a
full day) rather than a day count, so it matches the payroll system exactly. `hours` records
the time — 8 for a full day, 4 for a half — matching the payroll system.

The models, store and views already exist in **AppShellKit**: `WorkDaysStore`
(inject the app's `SupabaseClient`), `WorkDayPicker`, `LeaveBalancesCard`,
`LeaveProjectionsCard`, `WorkYearCalendar`. Spect writes these rows from its morning flow. Do not
re-implement any of it here.

What Horizon should do with it:
- Show remaining vacation when planning a trip — `WorkDaysStore.balances` gives
  allowance, taken and remaining per type for a year.
- Warn when a trip's working days would exceed what's left, before it's booked.
- On confirming a trip, offer to write its weekdays as `day_off` / `vacation` so the
  balance stays true without her marking each morning in Spect.

Note `LeaveType.countsAgainstAllowance`: holidays, winter break, bereavement and
jury duty are tracked but deliberately don't draw down a personal allowance.

Balances are **projected, not stored**. `leave_policies` holds the weekly accrual
rate, the cap and the weekday payroll posts on; `leave_anchors` holds a figure
read off the payroll system. `WorkDaysStore.projections` replays it week by week
— accrual pauses at the cap and resumes below it, and spending is applied before
accruing so a day taken mid-week frees room under the cap. Don't reimplement this
as `anchor + rate × weeks − used`; that overstates the balance near the cap.

## Which shell (changed 2026-12-27, horizon#49)

`MainTabView.usesSidebar` is true on iPad and Mac only. The iPhone Duo uses AppShellKit's `AppShell` folded AND unfolded
(tabs sit in the system side strip; other tabs under More), so a fold no longer swaps shells on the Duo.
- Never size a root page with `.containerRelativeFrame(.horizontal)`: it includes the side safe areas and clips the
  left edge next to the Duo strip.
- `EventsBoardView` / Plans is one `NavigationSplitView` at every width; switching containers lost Back after a fold.
- In `HorizonSidebarShell` (`\.inSidebarShell`) Home hides its Settings item; elsewhere Settings and Notes are on Home.
- A shell swap (iPad/Mac window resize) keeps `selectedTab` and root sheets and loses in-tab sheets and navigation paths.

## Folding the Duo: editors, pushes, toolbars, dates (horizon#4/#8/#9, 2026-12-08)

- **An editor that must survive a fold opens through `ShellContinuity.present(...)`** (MainTabView), which
  shows it from ONE root `.sheet(item: $continuity.editor)` above both shells. A sheet hosted inside a tab
  dies with the shell swap and takes the draft with it. `present` refuses while an editor is up OR still
  animating out (until `editorDidDismiss`); `foldSafeSheet` and the `editor` modifier use `enqueue`, which
  never refuses: a queued request opens after the current sheet's `editorDidDismiss` (a sheet's
  `onDismiss:` runs first, so a hand-off like paste → reservation editor needs no sleep). A plan reloads
  on `editorDismissals` only when `lastDismissedTripID` is its own (`\.sheetOwnerTripID`, set by
  `TripDetailView`). `ShellContinuity` is owned by RootView and cleared on an account change.
  `onDismiss` can be lost (MainTabView unmounts mid-close) or late (after the reset): `editorDidDismiss
  (generation:)` ignores a dismissal from before `resetForAccountChange` or one that matches nothing
  closing, and `present` / `shellDidAppear` finish a close older than `staleAfter` (2 s), so `shown`
  can never block editors forever.
- **A screen pushed from a tab root keeps its push in `continuity.pushes[tab]`**, so the trip/event under
  the editor is still there after the swap. After a delete from that editor, pop via `editorDismissals`
  (CountdownDetailView `popIfDeleted`).
- **`TripDetailView(trip:editsAboveShell: true)` only where the screen is pushed from a tab root** (Home,
  Countdowns, Events list); elsewhere its edit sheet stays local.
- **Any other sheet goes through `foldSafeSheet(item:/isPresented:, aboveShell:)`** (MainTabView), which
  hands it to the same root sheet (`ShellEditor.Kind.view`) where `aboveShell` is true, and is a local
  sheet elsewhere. `aboveShell: nil` reads `\.opensSheetsAboveShell`, which `TripDetailView(editsAboveShell:
  true)` sets for its sections and pushed lists (packing, purchases/expenses, documents) and every sheet
  resets to false: a root sheet cannot present over a sheet, so never pass `true` from a view that can
  itself be inside one. Anything presented from INSIDE the root sheet survives a fold on its own (Places,
  opened from Plans, lives there). Home's "See all" is a push in `pushes[.home]` (`.allCountdowns`)
  with its own pushes in `nestedPushes`; a sidebar tap calls `clearPushes(in:)`. Unsaved Notes-tab text
  lives in `continuity.noteDraft` (cleared on Save, Cancel, or opening another note).
- Still lost on a fold: screens PUSHED inside a plan (packing list, purchases) pop back to the plan,
  though a sheet open over them survives. Unverified on a real Duo.
- **Tabletop (`TabletopFold`) must keep every section of `standardLayout`**: plan above the fold,
  everything else scrolling below. Triggered only by a horizontal division band, so the book-fold
  Duo simulator never shows it; `TabletopFoldTests` cover the band maths.
- **Toolbar and sheet buttons: `Button(title, systemImage:)` + `.horizonToolbarLabel()`**
  (Shared/ToolbarLabelStyle.swift, `labelStyle(.titleOnly)`). On the Duo 27.1, `.titleAndIcon` and
  AppShellKit's `toolbarTextStyle()` render icon-only in sheet top bars, so Cancel/Save read as glyphs.
  Popcorn has the same rule (`popcornToolbarLabel()`).
- **Never compare Dates with `>=` / `<=`**: the iOS 27.2 simulator crashes in the back-deployed operator
  (launch SIGSEGV via `FamilyEvent` / `WidgetPublisher`). Use `isOnOrAfter` / `isOnOrBefore`
  (Models/DateOrder.swift, built on `<`, which is not affected).

## Split-view detail identity (2026-09-11)

`TripDetailView` owns a whole `TripDetailStore` plus edit/reservation/cover-photo
state seeded from the trip at init. Hosted in `EventsBoardView`'s split-view
detail column with no `.id()`, switching trips left the previous trip's entire
detail (and any in-flight edit) on screen under the newly selected trip. Fixed
with `.id(trip.id)` at the call site. `NotesTabView`'s equivalent split already
had this right (`.id(note.id)`, with its own comment) — match that pattern for
any new split-view detail screen. See `~/.claude/CLAUDE.md`'s "SwiftUI
conventions" section for the general shape of this trap.

## Countdowns: the plan is the countdown (2026-09-13)

`EventsStore.syncCountdown` writes a hidden `fam_events` copy for every dated plan
(linked, Vacation, not annual — `FamilyEvent.isPlanCopy`). Solstice's calendar reads
those rows, so they stay; Horizon never displays them — `CountdownBuilder` shows the
plan instead. A linked row that is NOT a copy is a countdown the plan was made from
("Plan a dinner" on the anniversary) and belongs to her:

- `syncCountdown` must never rewrite it (it used to — an annual anniversary became a
  one-off "Vacation ✈️").
- `deleteForTrip` deletes only the copy and unlinks the rest (it used to delete all); it is used for
  "Not going" (archive). **Deleting a plan does this in the database**: trigger
  `fam_trips_drop_plan_copy` (AFTER DELETE on fam_trips, migration `20261209190000`) applies the same
  rule in the trip's transaction, and the app only calls `EventsStore.forgetDeletedTrip` (local). A
  second request used to orphan the copy if it failed; `fam_events.trip_id` has no foreign key.
- Unlinking needs an explicit JSON null (`TripLinkPatch`); a synthesized Encodable
  drops a nil optional and PostgREST gets an empty update that changes nothing.

## Seeing past sign-in on a simulator

Debug builds take `-HorizonDemo`: auth is skipped and `DemoMode.seed` fills the
stores; `TripsStore` / `EventsStore` / `FamilyStore` `load()` return early while it's
on, or the first refresh would wipe the sample data. Everything is `#if DEBUG`.
`xcrun simctl launch <udid> com.stephanieraymos.horizon -HorizonDemo`

## Nights vs days: `fam_trips.overnight` (2026-09-13)

A multi-day plan is either a stay (count nights) or something she goes to each day
and comes home from, like a festival (count days). `overnight` is nullable: NULL
means "the kind's default" (a trip stays over, events don't), so every existing row
kept showing exactly what it did. Show a plan's length only through
`Trip.lengthLabel` ("3 nights" / "4 days"), never `nights` directly. Aftershock is a
`trip` with `overnight = false`. `encode` always writes the key, so switching back
clears it; older builds that don't send it leave the column untouched on upsert.

## `fam_trips.notes_content` is shared with Carousel (horizon#11, 2026-12-05)

Carousel writes the full RichBlocks format into the same column. Traps:
- **Decode is tolerant and lossless.** Unknown block types become `.unsupported` (shown
  read-only) with `rawType`; unknown keys live in `ContentBlock.extra` / `RichRun.extra`
  and are written back. Run extras ride the editor's text storage as
  `.horizonRunExtra`. Never drop `extra` on encode; re-id `extra["children"]` with
  `ContentBlock.reIdentified` whenever a block gets a new id.
- **An attributed-string value must be archivable.** Copy/drag runs `NSKeyedArchiver`
  over the selection; a plain NSObject value throws `encodeWithCoder:`. `.horizonRunExtra`
  holds canonical JSON (a String, `RunExtraAttribute`). The coordinator strips it from
  typing attributes at a run's EDGE, so a word typed after a link doesn't join it, but
  keeps it strictly inside a run (`RunExtraAttribute.isInsideRun`), so a word typed
  mid-link stays in the link instead of splitting it in two (horizon#12).
- **`coordinator.runs` must be re-pointed on every update** (`updateUIView` and
  `updateNSView`). `ForEach($blocks)` element bindings are index-based, so a binding
  captured in `init` reads and writes another block after an insert or delete above.
- **`pushModel` calls `setRuns` at once when `onPlainChange` rewrites the block**, or the
  next key re-splits the stale "head\ntail" storage.
- **Every write the coordinator makes to `runs` goes through `recordPush`, and
  `updateUIView` / `updateNSView` call `syncFromModel`, never `setRuns` directly**
  (first fill: `seed`). The pending list is how a late echo of her own keystroke is told
  from an external change; a new write path that skips `recordPush` brings the caret clamp back.
- **The notes editor seeds ONCE (`TripNotesLoadGate`).** It is pushed inside a tab's
  NavigationStack, so `.task` re-runs on every tab switch back; a reload there wiped
  unsaved typing. Cancellation (leaving mid-load, incl. `URLError.cancelled`) is not
  a load error, and the next appear retries.
- **Unreadable ≠ empty.** `Trip.notesUnreadable` / `TripNotesServerCopy.unreadable`
  mark a column that is present but undecodable; the editor shows it read-only and
  `saveTripNotes` refuses to write over it.
- **Save only through `TripsStore.saveTripNotes`**, guarded on the raw `updated_at`
  string (`.eq("updated_at", token)` + `.select`). The editor reads notes + token fresh
  on open (`refreshTripNotes`). Never add `notes_content` to `Trip.encode`: a whole-row
  upsert would overwrite Carousel's edits.
- **`BlockSmartEdit.reconciled` is the save choke point** (via `BlockDocumentEditor.cleaned`
  and `saveTripNotes`): it makes every block's `text` agree with its `runs` before anything
  is written (horizon#13). `cleaned` then drops only TRAILING empty rich blocks; blank lines
  between paragraphs are content, as in Carousel.
- **Edit a block's text in exactly one write.** Fields that are not the rich editor (timeline,
  caption) go through `BlockSmartEdit.setPlainText`; the rich editor through
  `ContentBlockRow.runsBinding`, which builds the new block from one read and assigns it
  once. Both clear undecodable `extra["runs"]`, which an untouched block round-trips.
  A two-step setter (`text = …` then `runs = …`) re-reads a snapshot that is stale when
  UIKit flushes queued keys during a SwiftUI update.
- **Record what was WRITTEN, never a readback.** Return focuses the new block from inside
  `updateUIView`; the old text view resigns there and UIKit flushes queued keystrokes into
  it synchronously, inside the update pass, where binding reads return the pre-update value.
  `pushModel` recorded the readback, `syncFromModel` then accepted that stale value as her
  own echo and reset the storage: the words typed straight after Return were lost
  (2026-12-08, measured on the iOS 27.0 simulator). Tests:
  `testKeysTypedWhileTheBindingReadsAStaleSnapshotAreKept`. Since horizon#15 (2026-12-09) the
  focus claim itself is deferred out of the update pass (`FocusClaim.run`, bounded retries, always
  clears the request) and `insertAfter` sets `focusRequest` in the same turn as Return.
- **Rows detach on dismantle** (`dismantleUIView` / `dismantleNSView`): a deleted row's
  coordinator must not write late through its index binding into the block that moved up.
- **Unsaved trip-note edits live in `TripsStore.notesDrafts`** (in memory, per trip,
  `@ObservationIgnored`), because a tab re-tap or the sidebar shell's `.id(selection)`
  remount tears the editor down without asking. A draft carries the base and token it was
  typed against, so a restored draft still meets the `updated_at` guard and the conflict
  alert. Cleared on Save and Discard, and by `TripsStore.resetForAccountChange` on sign-out or an
  account switch (RootView, horizon#2).
- **Block ids are made unique on decode** (`TripNotesSync.uniqueIDs`, from RichBlocks
  3fcb9d7), DETERMINISTICALLY: the save guard compares whole blocks, ids included, so a
  random re-id would make every save a false conflict. Non-UUID ids are still re-id'd
  randomly in `ContentBlock` decode, which has exactly that effect for such a document.
- **An alert whose buttons need state uses `alert(_:item:)` / `confirmationDialog(_:item:)`**
  (back-deploys to iOS 15; no Equatable/Identifiable needed). Buttons and messages must use
  the item passed to the closure, never the `@State`: the dismissal clears it before the
  button runs, so a button reading `@State` sees nil and does nothing.

## Packing rows → Orbit tasks: an RPC plus a sweep, never an insert trigger (2026-12-07)

A NEW `fam_trip_packing` row gets its Orbit task from `TripDetailStore.requestPackingTasks`
(RPC `fam_horizon_packing_create_tasks`, family migration `20261207070000`), called only for
ids that were not already in `packing` (savePacking, addPackingLine, applyTemplate, copyReusableItems; 500 per
call). **PENDING: `20261207070000` is not applied yet, so neither the RPC nor the cron exists and
new items get no task.** Failure is logged, never shown: the cron `fam-packing-sweep` (every 5 min, rows 3 min
to 24 h old) retries, and the app must work while the RPC does not exist. Only
`family_list_missing` / `_ambiguous` produce one dismissible notice on the packing list.
**Never add an AFTER INSERT trigger for this.** Orbit writes the row and its mirror in TWO
requests (row first, then `tm_task_trip_mirror`); a trigger fires between them, creates a
second task, and Orbit's mirror insert then collides. The sweep adopts Orbit's task instead.

## Packing lines: Shared / Each person / one person (2026-12-27)

`20261227190000_horizon_packing_each_quantity` (live version `20261228070859`) and `20261227191000`, covers
readable by the family (live version `20261228070912`), ARE applied. Probe: `supabase/tests/packing_each_probe.sql`; rollbacks in `supabase/migrations/_rollback/`.
- One row per person stays the model. `pack_group` links the copies of an Each person item; `member_id` null with no
  group is Shared. Use `PackingModel.lines`, never a name match.
- **Quantity and `pack_group` are always encoded** (explicit null group); **`checked_by` / `checked_at` never** (the
  database stamps them, an upsert would overwrite the stamp).
- Renaming or reassigning ONE copy takes it out of its line (trigger, mirrored by `detachedIfChanged`). Edit a whole line
  only with `setPackingLine`; build an edited row from the existing one, or its quantity and link are lost.
- Spread an item with `strictTravelers`, never `travelers` (that one falls back to the whole family).
- `savePacking` on an existing row PATCHes only the changed fields (`PackingPatch`), never `checked` or `pack_group`: the
  row on screen may be older than a child's tick. An explicit null clears the person or category.
- `setPackingLine` sends every copy's id (`PackingModel.allLineIDs`). A drag or menu move goes through `PackingModel.move`,
  which refuses to hand one person's copy to someone else.
- **Only an admin gets the app** (`HorizonAccess`): any other role gets `MyPackingView`, fed by the `fam_horizon_my_packing*`
  and `fam_horizon_packing_tick` functions. A new load, intent, widget or Spotlight publisher must check for full access.
  Demo: `-HorizonDemo -HorizonDemoRole child` (one trip) or `child-trips`.
- All packing inserts go through `PackingWrites`, which retries without the new columns on a server that lacks them.
- Ticks go through `fam_carousel_set_packing_checked`, so the linked Orbit task follows.

## Never put a `PhotosPicker` inside a `Menu`

Choosing it dismisses the menu, and the menu takes the picker's presentation with it:
the row closes the menu and nothing opens. Trip Resources' "Photo / image" shipped
like that (reported 2026-09-18). In a menu, use a plain `Button` that sets a flag, and
present with `.photosPicker(isPresented:selection:matching:)` on the enclosing view.

## Cover banner: never layer a Button over a PhotosPicker

Reframe used to float over a full-banner `PhotosPicker`, and on her phone taps
on it opened the photo picker. The simulator did NOT reproduce this (the same
build's Reframe opened Adjust Cover), so don't trust a simulator pass on overlapping
hit targets. With a cover set, the photo is not a picker; Reframe (Button) and
Change (PhotosPicker) are separate pills with nothing under either one.
A helper `func` returning `some View` can't be called inside a `PhotosPicker`
label closure under Swift 6 (non-Sendable result into a nonisolated context).
Write the label inline.


## Adjust Cover previews at the BANNER's shape (2026-09-14)

`CoverCropView` used a fixed 240 pt preview while the trip banner is 170 pt tall.
Aspect-fill overflows on only ONE axis, and which one depends on the frame's shape,
so a photo that overflowed the banner top-to-bottom fit the preview exactly on that
axis: every vertical drag did nothing ("it won't let me drag"), and the only axis
that moved was one the banner never shows. `TripDetailView` now measures the banner
(`onGeometryChange`) and passes `bannerAspect`; overflow is recomputed each layout
from the loaded image size, not measured once in a `.task`. Any new surface that
reframes a photo must preview at the shape it will be shown at.

## Exact times: `fam_events.event_time`, `fam_trips.start_time` (2026-09-14)

Both are Postgres `time` (local wall clock, no zone), nullable, "HH:mm:ss" as a
String in Swift (`TimeOfDay`). NULL = all day = count to the start of the day, which
is every row from before this. `FamilyEvent.nextMoment` / `Trip.startMoment` combine
date + time via components, never `bySetting:`.

- `Trip.startTime` is decode-only; saved via `TripsStore.saveStartTime` — from the
  plan header's "Add a start time" AND from TripEditView's "Start time" toggle (which
  patches after the upsert, only when it changed) — so the plain trip upsert (which
  omits it) never clears it, and neither do EventActions' or Duplicate's saves.
- `EventsStore.upsert` ALWAYS writes `event_time` (custom `encode`), so turning the
  time off in the editor clears it. `saveTime` / `saveNote` / `saveCover` patch one
  column with an explicit JSON null. A synthesized Encodable drops a nil optional and
  PostgREST then changes nothing — `clearTripCover` had exactly this bug ("Remove
  cover photo" never removed it) until this commit.
- The note IS `fam_events.description` (the editor's old "Description" field).

## Countdown cards tick every second

`CountdownCard` / `PeriodCard` / `LiveCountdown` each run a 1 s `TimelineView`. Rows
are cards in a List (`cardRow()`: clear background, no separator, zero insets) with
the NavigationLink hidden behind the card — a link label draws a chevron. Countdown
cards keep ONE contextMenu + swipe (the measured-safe pairing). Countdown photos
live in `fam_events.cover_photo_url` as storage paths (`covers/event-…`); The Glade
decodes the column but draws nothing from it.

## `AdjustableCoverImage`: the image must be CENTRED before the offset (2026-09-14)

`layout` returns an offset measured from a centred, oversized image. A
`GeometryReader` pins its child top-leading, so from July until 2026-09-14 every
cover was drawn half its overflow off: focus 0.5 showed the TOP edge, focus < 0.5
opened a blank gap, the bottom of the photo was unreachable. Nobody saw it because
the default showed a plausible top crop. The fix is the trailing
`.frame(width: geo.size.width, height: geo.size.height)`, which centres it. A
`fam_trips` focus saved before the fix was chosen against the pinned rendering.

`HorizonImageLoader.cachedStorageImage` joins concurrent loads of one path
(`InFlightLoads`): the banner, Adjust Cover's preview and its measuring load used
to each mint a signed URL and download the same photo. Adjust Cover is
`.interactiveDismissDisabled()` so a vertical drag reframes rather than pulls the
sheet (a UIKit pan that `highPriorityGesture` does not outrank).

Single-column patches (`EventsStore.patch`, `TripsStore.saveStartTime`) ask for the
row back with `.select("id")`: fam_events/fam_trips writes are admin-only by RLS and
a filtered-out UPDATE is a silent 204, which read as "saved" for the child account.
`syncCountdown` takes `startTime:` so the plan copy Solstice reads carries the time.

## Countdown photos reframe too: `fam_events.cover_focus_x/y` (2026-09-14)

Same shape as `fam_trips`' (double, NOT NULL, default 0.5). Decode-only on
`FamilyEvent`; written only by `EventsStore.saveCoverFocus`, and `saveCover` resets
both to 0.5 with every new (or removed) photo. `CoverCropView` is host-agnostic:
`init(cover:focus:title:bannerAspect:onSave:)` — the plan banner and the countdown
detail each pass their photo, focus, measured shape and save closure. `onSave`
returns Bool: on false the sheet STAYS OPEN with its own alert (an alert raised on
the host while the sheet is closing can be dropped). Both saves (`TripsStore.
saveCoverFocus`, `EventsStore.saveCoverFocus`) ask for the row back to catch an
RLS refusal. The detail's photo uses the card's `@ScaledMetric` height and the
list's 760 pt readable width, so it is the card's shape at any text size / on iPad. The countdown
detail's photo preview is deliberately the small card's height (148) so Reframe
previews the card's framing; the large "Next up" card (196) frames slightly
differently, since focus is a fraction of the spare area, not a point.

## `fam_dates` is shared with Popcorn (horizon / popcorn#38-39, 2026-12-08)

- **Column ownership:** Popcorn writes `prep_movie_ids`, `prep_prompted_at` and
  `with_person_ids` (the movie-date prep). Horizon's `DateUpsert` never encodes those three
  keys, and sends `movie_id` only when the movie actually changed (`movieChanged:`). A
  Horizon save must never null them; do not switch to encoding the whole `DateNight`.
- **RLS is admin-only** (`fam_is_admin()`), and a refusal is 200 with zero rows, no error.
  Every write ends in `.select()` and treats an empty answer as refused.
- **The Dates tab reloads on every appear and on `scenePhase == .active`**, because a date
  planned in Popcorn otherwise never appeared without a pull-to-refresh. `DateNightsStore.load()`
  is single-flight (a second caller joins the running task) and publishes only on success.
- Toolchain: the installed **iOS 27.2 simulator is a beta seed where `Date >=` / `<=` crash**
  (the back-deployed symbol is missing). App code avoids them (`isOnOrAfter` / `isOnOrBefore`, see
  "Folding the Duo" above); still run unit tests on 27.1 or 27.0.

## Phase 4 reliability traps (horizon#2/#7/#10, 2026-12-08)

- **Non-admin expense writes end in `.select("id")` and treat zero rows as refused**
  (`requireRows` → `ExpenseWriteRefused`): RLS lets a member write only rows they logged,
  and a refusal is 2xx with no rows. **Splits are admin-only**; a non-admin save leaves them
  alone (`TripExpensePermission.shouldRewriteSplits`). A nil `currentMember` (not loaded yet)
  is "unknown", not read-only: the row stays editable and the server refusal reports.
- **`ActionErrors.shared.report` is the one user-error path.** Store methods an editor calls
  return `Bool`; the editor dismisses only on `true`, so a failure leaves her edits on screen.
  The alert lives in its OWN overlay window (`ActionErrorWindow`, windowLevel `.alert`), never
  on the top sheet: an editor that calls `dismiss()` after a failed save took a sheet-presented
  alert down with it. A second error while one is up is queued (identical text coalesced); after
  the last OK the window is hidden and released and key status returns to the app window.
  Measured on the iOS 27.0 simulator 2026-12-08. Don't move it back onto the VC stack.
- **A reload after a write uses `load(joining: false)`, never a join.** A joiner gets a flight
  that started before the write and publishes pre-write rows. The newest flight owns
  publishing, `isLoading` and `loadTask`.
- **Every write that changes local state without a reload calls `noteWrite()`.** In the
  `LoadFlight` stores it only stops a LATER load from JOINING a flight that began before the
  write; it does not stop that older flight from publishing (reload with `joining: false` for
  that). In `TripDetailStore` (`writeCount`) it does gate publishing: a flight whose fetch saw a
  write land refetches, up to `maxFetchesPerFlight` (3) times, and if still contended publishes
  nothing but schedules a follow-up load (bounded, `maxFollowUps`), so the trip never stays
  stale or empty because a write raced its load.
- **Face ID sign-in:** the keychain item is `.biometryCurrentSet` (a new enrolment
  invalidates it), it is KEPT on sign-out so Face ID can sign back in, and the feature is off
  on Mac.
  The code is `BiometricAuth` from `../SupabaseSessionKit` (horizon#10); Horizon's keychain
  settings are `HorizonAuth.biometricConfiguration` and changing one forces a re-enrolment.
- **Sign-in is SupabaseSessionKit's `AuthSession`** (`horizonAuth`, App/SupabaseManager.swift; the
  client is `FamilyBackend.makeClient`). Horizon-only pieces live in Auth/HorizonAuth.swift: the
  keychain config, the expired-session line, the `didSignOut` hook, `offerBelongs`, and
  `StoredSessionWatch` (the offline launch below, which the kit doesn't model). Store resets stay in
  RootView's `.task(id: auth.userID)`.
- **`webcredentials:stephanieraymos.com` needs the Associated Domains capability in the
  provisioning profiles** (iOS and Mac). Signed device and Mac builds fail until they carry it;
  simulator and unsigned builds don't show it.

## Phase 5 platform traps (horizon#3/#5/#6, 2026-12-08)

- **The on-device capture model can hang forever.** On the iOS 27.0 simulator
  `OnDeviceCaptureParser.isAvailable` is true but the call never returns (it hung a test run
  8+ min). `CaptureRouter` wraps it in `CaptureDeadline.run` (`onDeviceTimeout`, 20 s) and
  falls back to parse-capture with reason `timeout`. The live eval
  (`testOnDeviceModelAgainstTheGate`) is opt-in: `TEST_RUNNER_HORIZON_CAPTURE_EVAL_LIVE=1`.
- **Xcode 27.2's Swift compiler crashes on a closure literal written inline** in a ternary,
  `??`, `.map` or an init argument of a closure type (`CaptureRouter.Engine`). Declare a typed
  `let x: Engine = { ... }` first.
- **The widget and app group need portal registration.** A signed device build fails with
  "Provisioning profile ... doesn't support the group.com.stephanieraymos.horizon App Group"
  until the App Group is enabled for both bundle ids in the developer portal. This already
  happened once: commit 41d4ccb removed an earlier widget because its App Group was never
  registered and device builds broke. Register the group BEFORE the next device build or ship;
  do not remove the widget again to get green. Simulator and Catalyst (no widget,
  `platformFilter: ios`) build without it.
- **Widget and Spotlight wait for `StoredSessionWatch.authResolved`** (`AccountPublishGate`): `session` is
  nil on cold launch until `authStateChanges` delivers, and clearing on that nil wiped the widget
  and the index on every launch. Only a resolved signed-out state clears. The widget also waits
  until trips, events AND family have loaded (`hasLoaded` on each), so it never publishes a
  partial snapshot that the unchanged-skip would then keep.
- **A nil `initialSession` is not "signed out" while `currentSession` is still stored**: with
  `emitLocalSessionAsInitialSession` off (kept off in `FamilyBackend.makeClient(...)`, unlike the kit's
  default), an expired token whose refresh fails offline arrives as
  nil (a dead refresh token instead deletes the stored session and sends `signedOut`).
  `AuthEventRead.classify` → `StoredSessionWatch.storedSessionUnavailable`: publishers wait, intents throw
  `.loadFailed` at once; the app shows `OfflineSessionView` (`RootScreen.decide`, horizon#16),
  which retries until the refresh lands.
  NextTrip/TripWeather deliberately answer on a locked phone; AddToTrip `.requiresAuthentication`.
- **Intents validate the session like RootView** (`IntentStores.loadedTrips`): `.signedOut` only
  for no or a dead session; offline or a failed load is `.loadFailed`. `AddToTripIntent` requires
  authentication, refuses an identical add within 60 s (`IntentLogic.RecentAdds`), and its
  `TripDetailStore` has `reportsFailures = false` so a failure is thrown to Siri, not also alerted.
- **App Intents share the UI's stores** through `IntentStores`, set in `HorizonApp.init`; a
  store created inline in a `@State` default would give intents a second, empty copy.
  Spotlight entities are cleared in `RootView.resetForAccountChange` (`SpotlightIndex.clear`).

## parse-reservation: AI drafts are family-only and capped (horizon#17, 2026-12-09)

- **Signed in is not enough, and neither is having a family**: the family project allows sign-up and
  `handle_new_user` gives every new login a people row and its own family. Access is an ALLOWLIST,
  `fam_ai_allowed_families` (migration `20261209180000`; RLS on, no client grants, no policies),
  seeded with only the owner's family. Add a family there by SQL; there is no app path.
- **One gate, in the database**: `fam_horizon_ai_draft_reserve()` (SECURITY DEFINER) returns text:
  `not_allowed` (no uid, or family not on the allowlist) → `not_available` (403, "not available for
  this account"); `global_limit` (200 per UTC day across everyone, advisory-locked) and `user_limit`
  (40 per user per UTC day, `fam_horizon_ai_usage`) → `rate_limited` (429); `ok` → model call.
  Anything else is `try_later`. The edge function relies on this result alone (`reserveOutcome` in
  logic.ts); it is called only after the body validates, right before the model call.
- **A long paste hits the 45 s abort (`CALL_TIMEOUT_MS`), not max_tokens (12000).** An abort on a
  paste over 4000 chars (`LONG_PASTE_CHARS`, `classifyAbort`) is `one_at_a_time` (422, "paste one
  booking at a time"), a shorter one `try_later`; a `max_tokens` stop is also `one_at_a_time`.
  The app maps every code in `ReservationDrafter`; a new server code needs a case there too.
- **Times are device-local wall clock** (`HH:MM` as written in the email, no zone), like `event_time`.
- **The live model call has never been verified end to end** (only `deno test` on logic.ts and the 401).

## Layout trap: scaled decorative images never go in a ZStack beside content (2026-12-22)
A `@ScaledMetric`-sized watermark/backdrop symbol placed as a ZStack sibling of card content widens the whole card at accessibility sizes (a ZStack takes its widest child, `.frame(maxWidth: .infinity)` does not clamp it), so the content is centred and clipped on both sides. Put decorative images in `.overlay`/`.background` of the sized view instead (fixed in `CountdownCard.tintFill` and `PeriodCard.backdrop`, horizon#20). Check at `accessibility-extra-extra-extra-large`, not only `large`.

## Trip Mode traps (horizon#22, 2026-12-23)

- **Upsert with explicit nulls.** `fam_trip_mode_overrides` is upserted on `user_id,trip_id`; an omitted key keeps the old value on conflict. `TripModeOverrideWrite` encodes `encodeNil` for a cleared side. Do not switch it to synthesized Encodable.
- **Unknown is not home.** Until overrides, trips, family and `currentMember` have all loaded, or after a failed load, `TripModeStore.state` is `.unknown`. Never treat it as "not away", and never publish or clear anything from it.
- **No `Date` comparison.** Days are "yyyy-MM-dd" keys compared as civil-day ordinals (`TripModeDay`); `Date >=`/`<=` crashes on the iOS 27.2 simulator, and the rule has to be the same on the widget's clock.
- **The widget carries the last `tripMode` when unknown** (`WidgetSync.tripModeField`): unknown never removes the field and never causes a reload; only `.home` clears it. The widget is not gated on Trip Mode having loaded.
- **The widget is hidden in StandBy and on the Lock Screen by design** (`.disfavoredLocations`, `.privacySensitive()`): the trip name and "Day N" must not show on a locked device. Trip Mode appears in no notification, Spotlight item or intent.
- Writes end in `.select("id")` and, except Back to trip dates (zero rows = already gone), a zero-row result is a refusal; every write is followed by `load(joining: false)`.
- **The trip editor keeps `fam_trip_attendees` in step with `travelers` (horizon#36).** `TripEditView.save()` -> `TripModeStore.saveWithTravellers`: for a `.trip`, `preflight` (fresh `travelers` + rows; a failure or a full 500 page saves nothing), merge (`TravellerRowSync.mergedTravellers`: server list minus her removals plus her additions, so a stale save keeps both), `trips.save`, start time, then `syncTravellers` re-reads the rows and writes `TravellerRowSync.plan`. Only names she added or removed are touched. **Insert only roster people** (unique name match, `member_id` set, never a name-only row, never an upsert on this table); a declined row flips to going; a removal deletes every matching row; party to trip also deletes non-declined rows of people not picked. A 23505 (`fam_trip_attendees_uniq_member`) on insert is success; update zero rows is a refusal; delete zero rows is fine. `Trip.encode` always writes `travelers` (null when nil) or clearing everyone would not save, and `TripsStore.save` asks for the row back (zero = refused). No migration: the table's policies are unchanged.
- **Editor baselines (horizon#36): never derive them from a plain `let` on a sheet whose parent observes the store.** `TripDetailView` re-inits `TripEditView` with a fresh trip whenever `TripsStore` publishes, so `originalTravelers`, `originalKind` and `neverSaved` are `@State(initialValue:)` and never updated after a failed sync (a retry must use the same baseline; a server-side add must not read as her removal). "Never saved" is `trip.createdAt == nil` alone: "Plan a trip here" and Someday open an unsaved trip that already has a name. The plan is built from HER diff only (editor list vs baseline); the merged list is used only for the party-to-trip sweep.

## Trip setup offers (horizon#22 phase 3e)

- **The ledger is `fam_trip_setup_items`, read once per account by `TripSetupStore`** (Views/Trips/TripSetupSection.swift, AppShellKit `TripSetupClient`). `TripSetupSection` appears under `TripModeCard` only for a traveller (same gate), loads on appear (`loadIfNeeded`, single-flight, `limit` + `order` in the client), and a failed load leaves `hasLoaded` false: the section hides, never shows "0". Reset in `RootView.resetForAccountChange`.
- **Counts are rows with `outcome == "created"`** for the trip and target (a habit row is one habit on one day). Undo removes all of one app's created days (`fam_trip_setup_undo`); the answer is `{undone, changed, refused}` and the line says "Removed N. M you had changed were kept." `refused: true` is a normal 200 answer, so it is reported through `ActionErrors`, not treated as done. Every write is followed by `load(joining: false)`.
- **"N days are after your return"** = created days after the effective end (`TripModeWindow.end`: the return day, or the day Trip Mode was ended early), then `fam_trip_setup_trim` for both apps keeping [earlier of first created day and depart, effective end]. Day keys and ordinals only (`TripSetupSummary`); never `Date >=`.
- **Layout:** the "text · Undo" row is an `AnyLayout` that stacks at accessibility sizes (check `accessibility-extra-extra-extra-large`); no scaled decorative images. Strings never contain the trip name or destination.
- **Demo:** `-HorizonDemo` seeds a fake ledger for "Tahoe weekend" (`TripSetupStore.seedForDemo`); undo is local there.

## Trip totals count each purchase once, using Bread's bank links (2026-12-25)

`public.fam_trip_txn_links` (Bread's link between a bank charge and a trip) is **read-only for
Horizon**: one `select` in `TripDetailStore.fetchBankMarks`, no insert/update/upsert/delete, no
migration. The rule lives in ONE place, `Shared/TripSpend.swift` (pure, `TripSpendTests`):
- **An expense is covered ONLY by `mode = 'include'` with its `expense_id`.** Count the BANK amount, once,
  never both; several includes on one expense are summed; an include with nil `amount_cents` falls back to
  the typed amount; an include whose `expense_id` is not in the loaded expenses is ignored (NOT bank-only);
  an include on a not-purchased expense does not move it into Spent. `exclude` never adds spend, and an
  exclude carrying `expense_id` leaves the typed expense counted.
- **Cents vs dollars:** `amount_cents` is CENTS, `fam_trip_expenses.amount` is DOLLARS. They meet only in
  `TripSpend.dollars(fromCents:)` / `cents(fromDollars:)`; sums are integer cents. `amountCents` appears
  only in `TripTxnLink` and `TripSpend` (plus the legacy `TripPurchase`).
- **Unknown is not zero:** `bankMarks == nil` (not loaded / failed) falls back to typed amounts; a full page
  (`count == TripsStore.rowLimit`) makes bank-only spend unknown (nil, not added, dedupe off).
- **Publish links only with expenses** (`apply`): a link whose expense is not on screen reads as bank-only
  and double counts. A failed link fetch keeps the previous links. `deleteExpense` mirrors the server's
  `ON DELETE SET NULL` (`mirrorExpenseDeleted`).
- **No `shared` filtering in Horizon:** RLS returns her rows plus shared ones (a refusal is 200 + zero rows),
  family members total whatever RLS gave them. Settle-up and per-member totals stay on typed amounts/splits.
- **Dedupe mirrors Bread's `TripExpenseMatcher`:** a bank-only include covers a purchased, uncovered expense
  ("matched to bank") when cents are equal, the bank day is -1...+4 from the expense day (`spentOn`, else the
  `loggedAt` day), the merchant shares a word with description + `purchasedFrom` (letters/digits, 3+ chars, minus
  Bread's `twinStopwords`, copied into `TripSpend.stopwords`), and the pairing is unique both ways. Uniqueness is
  judged over ALL exact-cents + date-window pairs (word or not, dismissed pairs included). Dates are day numbers
  from "yyyy-MM-dd" Strings, never `Date`.
- **Two tables, both read-only:** the link table and Bread's pair-dismissal table (`pairDismissals`, one read in
  the same fetch, published with expenses like the links). A dismissed (expense, bread_txn_id) pair is never
  merged; unknown dismissals (failed read, never loaded, full page) infer NOTHING (unknown is not "none").
- **A bank-only include with nil `amount_cents`** is skipped in the sum but flags the figure (`bankIncomplete`, caption "no amount
  yet"); known charges always count. Unknown dismissals show "may include duplicates". The dismissal read is
  scoped by the loaded expense ids. Undo (`restoreBankMatches`) sits behind a confirmationDialog and `.borderless`.
- **"Count separately" is device-local** (`BankMatchDismissals`, UserDefaults keyed by account), never a DB
  write; a dismissed link is never re-merged. Undo lives in the expense summary (`restoreBankMatches`). Demo mode seeds one of each case (`DemoMode.detailSnapshot`).

## Redesign (2026-12-25/26): traps paid for

- **Never count days with `calendar.ordinality(of: .day, in: .era, for:)`.** It rolled over at UTC midnight whatever
  `calendar.timeZone` said, so evening bookings, dates and due dates landed on tomorrow (after 5 pm Pacific in summer).
  `CountdownWording.ordinal` now moves the civil date into a UTC calendar first. Test with a late-evening time.
- **Itinerary writes rebuild whole day rows.** They run one at a time (`TripDetailStore.withItineraryLock`), and a booking
  sync re-reads the server's itinerary first and refuses if it cannot. Any new caller from outside the trip page
  (Home does) must load the plan fresh (`loadFresh()`) before editing or deleting.
- **A full-row `Button` swallows the long-press `.draggable` needs** (packing list, shopping).
- **The trip page is five tabs** (`TripPageTab`: overview, itinerary, pack, money, files) with a pinned rail and a quick-add
  bar in a bottom `safeAreaInset`; `TripDetailView` is the one owner of the bar's sheets.
- At accessibility sizes stack leading icon tiles above the text (`AnyLayout`), and drop the line limits.
- `ItineraryActivity` keeps JSON keys it does not know in `extra` (Models/ItineraryDay.swift) and writes them back:
  the column is shared with The Glade, so never drop `extra` when rebuilding an activity.
