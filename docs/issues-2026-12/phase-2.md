# Phase 2: Movie dates

**Repo:** popcorn + horizon
**Tickets:** popcorn#38, horizon#14, popcorn#39

## Order and approach
1. Shared data shape on fam_dates (movie_id exists; add going-with and prep link, with GRANT/RLS). Check Glade and Carousel reads.
2. popcorn#38 schedule from detail, list in Watch Together, banner on detail.
3. horizon#14 whole-library picker; poster and title on card and detail; clearing unlinks.
4. popcorn#39 one-time prep sheet and badge. Needs Phase 1.

## Done when
- Every acceptance criterion in each issue body is checked against a build, test, query or screenshot.
- Both apps build; a date written by either shape decodes in the other.
- Code review passed, committed, pushed; PLAN.md updated.

## Results
(filled in when the phase lands)

## Spec (from planning, 2026-12-08)

### Shared shape
`fam_dates` + `with_person_ids uuid[]`, `prep_movie_ids uuid[]` (both NOT NULL '{}'), `prep_prompted_at timestamptz`.
Migration: popcorn/supabase/migrations/20261208200000_fam_dates_movie_dates.sql. `movie_id` already exists.
- RLS is ADMIN-ONLY for read and write. Every write ends in `.select("id")`; an empty result is a refusal.
- `with_person_ids` are people.id (same space as fam_movies.watcher_ids). `created_by` is auth user id.
- Upcoming = `!idea_only && scheduled_at >= now` (Horizon's rule).
- No whole-row write may send a column it does not own.
- Carousel does not read fam_dates. Glade and OliverGlade do, and are safe (they never send the new keys).

### Horizon (#14)
- DateNight: decode the 3 new columns (read-only here). `DateNightsStore.load` gets `.limit(500)`; delete is select-checked.
- `DateUpsert`: custom encode that writes `movie_id` ONLY when the form changed it (explicit null on clear); never encodes the 3 new keys; no other field newly nulled.
- New DateMoviesStore: fam_movies (media_type movie; id,title,poster_url,release_date,year,status,watcher_ids,tmdb_status) ordered, limit 1000, lazy on picker open;
  `resolve(ids:)` bounded `.in` fetch for linked dates after dates load. `-HorizonDemo` returns samples.
- Form "Movie" row + searchable picker sheet (presented from the Form): sections "In theaters & opening soon" (release today-90...today+60),
  "Want to watch" (status want, watchers non-empty), "Everything else"; "Remove movie".
- HeroDateCard/DateCard show TMDB poster + title; non-movie dates unchanged.

### Popcorn (#38)
- MovieDate model + MovieDatesStore (guardedFetch/LoadFlight, `.not movie_id null`, order, limit 200; admin only, no request otherwise;
  demo seeded and no writes; wired to validateSession + onAccountChange). create (title = movie title, category "Activity", idea_only false),
  update (scheduled_at + with_person_ids only), delete, markPrepped (union prep ids + prep_prompted_at).
- "Plan a date" (ticket) beside Ask on movie detail, movies + admins only; ensure library row first for notInLibrary stand-ins.
  Sheet (.large): DatePicker (release date 7pm if future else tomorrow 7pm; no `bySetting:`), going-with from household minus viewer,
  local alert on failure; same sheet edits/removes (confirm).
- Detail banner for an upcoming date (tap to edit). "Movie dates" vertical section in Watch Together in every state (no horizontal ScrollView), tap opens detail.

### Popcorn (#39)
- Offer = earlier-released series parts (via seriesRef/SeriesPicker.offer), excluding the date's movie, later parts, and the viewer's want/watching/watched.
  Ignores SeriesHandledStore. SeriesPickerSheet "Catch up before <title>?", all preselected, screen/root host (never a row).
- Confirm: addSeriesPicks for the viewer only, then markPrepped. Dismiss: stamp prep_prompted_at. Lookup failure: no stamp. No earlier parts: stamp silently.
- On save in Popcorn, or next open for an unprompted upcoming date (one per launch, not over another sheet).
- "Prep" badge (computed; never tags): title in an upcoming date's prep_movie_ids and viewer's state want/watching. Library rows, Watch Together rows, detail header.

## Results (2026-12-08)
popcorn 39178a3, horizon 12b1822, migration applied. iOS + Mac builds pass; Popcorn 345 tests (iOS 27.0 sim). Duo sim, demo mode: schedule, banner, Watch Together, edit sheet, Prep badge clears on watched, Horizon picker.
Not verified: live writes and cross-app round trip, catch-up prompt on screen, saved-date cards in Horizon, Remove date, Mac. All three tickets stay open.
By design (issue #39 wording): earlier parts already wanted or watched are not offered, so they get no Prep badge. One prompt per date per household.
