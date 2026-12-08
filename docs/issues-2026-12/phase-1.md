# Phase 1: Movie series

**Repo:** popcorn
**Tickets:** #34, #35, #36, #37

## Order and approach
1. #34 series id/name on movies (migration + backfill path) and cached members from TMDB.
2. #35 one shared poster picker sheet, after every add path, plus a Discover row.
3. #36 reuse the picker after an ask; child asks parents only; nothing sends without confirm.
4. #37 Series grouping in classic list, sliders and Watch Together: one tappable row with poster and count.

## Done when
- Every acceptance criterion in each issue body is checked against a build, test, query or screenshot.
- make build, make mac and unit tests pass; demo-mode screenshots of picker and grouping.
- Code review passed, committed, pushed; PLAN.md updated.

## Results
(filled in when the phase lands)

2026-12-08, popcorn de37110 (pushed). Review and two fix passes done; 334 tests; Duo (outer + inner, simulator) PASS; Mac builds, only the Discover row seen running.
#34-#37 left open: Mac click-through. #34 also needs a live series write confirmed after ship.
Cosmetic leftovers: sliders series card shorter than posters; list series row spacing.
