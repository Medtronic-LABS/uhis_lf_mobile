# Mandatory Counselling Message Rating Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development, run through `/lw-feature` (`lw-implementer` per task, `lw-reviewer` after each). Steps use checkbox (`- [ ]`) syntax.

**Goal:** On every Nth visit (default 5) the SK must rate the AI counselling message before leaving the result screen.

**Architecture:** Counts over the on-device `member_assessment_history`, a gate that decides whether a rating is due, and a small block notifier that Step 3's exits read. App only.

**Tech Stack:** Flutter, `provider`, `go_router`, `sqflite` (`sqflite_common_ffi` in tests).

**Spec:** `docs/superpowers/specs/2026-12-23-mandatory-counselling-rating-design.md` (approved). Read it first.

> **Superseded:** the UX below (disabled Save, the `setShown`/`markRated` names, `ratingRequiredHint`), and the
> "no server changes, no schema change" constraint, are replaced by the spec.

## Global Constraints
- No server changes, no schema change.
- `COUNSELLING_RATING_EVERY_NTH` defaults to `5`; `0` or less turns the rule off.
- One visit = one member on one local date. Excluded services: `enrollment` and `medicalReviewServices`.
- Only rows with `practitioner_id` equal to the SK's `userFhirId` count.
- Never trap the SK: a gate error, missing SK id, unfinished read or disabled capture means not required.
- Log and send decision and reason only: no ids, no totals.
- UI copy only in `lib/core/constants/app_strings.dart`.
- Branch `feat/833-mandatory-counselling-rating`; commit subjects end `(#833)`. Public repo: no real data.

## Review Focus
- The member's history rows are replaced by server rows mid-flow: the decision does not change (Task 2).
- Evening visit at +06:00: counted on the local date (Task 1).
- A count or "visit today" read that never completes: the SK is not blocked (Task 3).
- The message arrives while the leave dialog is open: confirming does not skip the rating (Task 3).
- A vote cast during an upload: it stays pending (Task 4).

---

### Task 1: History queries

**Files:**
- Modify: `lib/core/db/member_assessment_history_dao.dart`
- Test: `test/core/db/member_assessment_history_visit_count_test.dart` (create; database setup as in `member_assessment_history_dedupe_test.dart`)

**Interfaces:**
- Produces on `MemberAssessmentHistoryDao`:
  - `Future<int> countOwnVisits({required String practitionerId})`
  - `Future<bool> hasOwnVisitToday({required String practitionerId, required String patientId})`
  - `Future<bool> isSavedOnDevice(String visitId)`

- [ ] **Step 1: Write the failing tests** (SK `'sk-1'`; noon dates unless stated):

| Test | Seeded | Expected |
|---|---|---|
| `services on one day count once` | `m1`: `anc`, `ncd` same day | count 1 |
| `days and members count separately` | `m1` two days, `m2` one day | 3 |
| `only the SK's stamped rows count` | `sk-1`, `sk-2`, unstamped, one each | 1 |
| `enrolment and medical review do not count` | `enrollment`, one of `medicalReviewServices` | 0 |
| `device row and server copy count once` | local visit, then its server row | 1 |
| `offline-registered member counts once` | device row without FHIR id, member later given one, server row | 1 |
| `numeric local id does not collide with a FHIR id` | local id `7` without FHIR id, another member with FHIR id `'7'` | 2 |
| `full history replacement keeps the total` | count, `upsertMany(..., replaceServerRows: true)` with the same visits | unchanged |
| `late evening counts on the local date` | two rows at 23:30 and 23:45 local on one day | 1 |
| `today is found by patient id and by FHIR id` | today's row for `m1` | true for both; false for `m2` |
| `yesterday or another SK is not today` | `m1` yesterday; `m1` today by `sk-2` | false |
| `saved on device` | local assessment with `encounterId` `v1` | true for `v1`, false for `v2` |

- [ ] **Step 2:** `flutter test test/core/db/member_assessment_history_visit_count_test.dart`. Expected: FAIL, methods undefined.
- [ ] **Step 3: Implement.** `countOwnVisits` is the query in the spec ("Visit total"), excluded services bound as arguments. `hasOwnVisitToday` uses the same source and filters, plus `date(datetime(h.visit_date,'localtime')) = date('now','localtime')` and:

```sql
(m.patient_id = ? OR m.fhir_id = ? OR h.member_fhir_id = ?
 OR (COALESCE(m.patient_id, '') = '' AND CAST(m.id AS TEXT) = ?))
```

`isSavedOnDevice` reuses `DeviceVisitIds.load`.
- [ ] **Step 4:** Run the test again. Expected: PASS.
- [ ] **Step 5:** Commit `feat(visit): count the SK's visits from history (#833)`.

---

### Task 2: The gate

**Files:**
- Create: `lib/features/visit/rating/counselling_rating_gate.dart`
- Modify: `lib/core/config/app_config.dart`, `lib/core/analytics/analytics_events.dart`, `lib/main.dart`
- Test: `test/features/visit/rating/counselling_rating_gate_test.dart`

**Interfaces:**
- Consumes: Task 1 methods; `AuthRepository.userFhirId()`.
- Produces:
  - `AppConfig.counsellingRatingEveryNth` = `int.fromEnvironment('COUNSELLING_RATING_EVERY_NTH', defaultValue: 5)`
  - `CounsellingRatingGate({required MemberAssessmentHistoryDao history, required Future<String?> Function() userFhirId, int? everyNth, bool? captureEnabled})`
  - `Future<bool?> hadVisitToday(String patientId)`: null when unknown (no SK id, or the read threw) or when the feature is off (nothing is read)
  - `Future<bool> isDue(String visitId, {required bool? hadVisitToday})`
  - `AnalyticsEvent.ratingGate` = `'rating_gate'`, `AnalyticsParam.reason` = `'reason'`, `AnalyticsParam.ratingRequired` = `'rating_required'`

Each `isDue` call sends one `ratingGate` event. `AnalyticsParam.result` is `due`, `not_due` or `failed`; `reason` is the first match of: `off` (N ≤ 0), `capture_disabled`, `no_practitioner`, `today_unknown` (failed), `nothing_saved`, `visited_today`, `no_counted_visit`, `error` (failed), `not_nth`, `nth`.

- [ ] **Step 1: Write the failing tests** with a fake history DAO and a capturing `Analytics.sink`:
  - `due on multiples of N`: totals 5, 10 → true; 0, 4, 6 → false.
  - `not due, with its reason`: one case per reason above except `nth`.
  - `count throws`: false, `result: failed`.
  - `rows replaced mid-flow do not change the answer`: `hadVisitToday: false`, saved, total 5 → true without querying today again.
  - `event carries no ids or totals`: params are exactly `result` and `reason`.
- [ ] **Step 2:** Run the file. Expected: FAIL.
- [ ] **Step 3: Implement.** Catch `Exception` only, log with `debugPrint`. `captureEnabled` defaults to `AppConfig.visitContentTelemetryEnabled`. Provide it in `lib/main.dart` next to `VisitContentService`, using `_mahDao`.
- [ ] **Step 4:** Run the file and `flutter analyze`. Expected: PASS, no new issues.
- [ ] **Step 5:** Commit `feat(visit): decide when a counselling rating is due (#833)`.

---

### Task 3: Block Step 3 until rated

**Files:**
- Create: `lib/features/visit/rating/counselling_rating_block.dart`
- Modify: `lib/features/visit/visit_flow_screen.dart`, `visit_flow_header.dart`, `lib/core/constants/app_strings.dart`, `assets/translations/strings.json`, `scripts/manual_bangla.py`, `test/helpers/step3_harness.dart`
- Test: `test/features/visit/step3_mandatory_rating_test.dart`

**Interfaces:**
- Consumes: Task 2.
- Produces:
  - `CounsellingRatingBlock extends ChangeNotifier`: `bool get due`, `bool get blocked` (due, shown, not rated), `void setDue(bool)`, `void setShown(bool)`, `void markRated()`
  - `NabaStrings.ratingRequiredHint`, key `Naba.ratingRequiredHint`: `Rate this message to finish the visit`; Bangla draft `ভিজিট শেষ করতে এই বার্তাটির মূল্যায়ন করুন`
  - `VisitFlowHeader.onPatientTap` (`VoidCallback?`), replacing the direct push when given
  - `pumpVisitFlowAtStep3(..., CounsellingRatingGate? ratingGate)`; the default fake is never due

- [ ] **Step 1: Write the failing tests.** Script the plan with `NabaPlanSource.online` returning `whatsappSummary: 'Online whatsapp'`.
  - `due: Save is disabled with the hint above it`.
  - `due: either thumb enables Save` (no `VisitContentService` in the harness, so the save fails).
  - `due: system back, patient name and household chip stay, show the hint and scroll to the thumbs`.
  - `message arriving while the leave dialog is open: confirming stays`.
  - `not due`, `blank message`, `stored vote`, `gate never completes`: each leaves Save enabled.
  - `helpful_vote carries rating_required`: `'true'` when due, `'false'` otherwise.
- [ ] **Step 2:** Run the file. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - `_VisitFlowState` creates the block, calls `hadVisitToday(widget.patientId)` in `initState`, keeps the future, and passes both down.
  - Step 3 awaits it, calls `isDue` once, and sets `setDue` if still mounted.
  - The card renders only for a non-blank message; `setShown(true)` once the thumbs are built and enabled (after the frame), `false` in `dispose`; `markRated()` on a tap before saving, and on a restored vote.
  - Save listens to the block. `PopScope` (already `canPop: false`) and header `onBack` check `blocked` before and after the leave dialog. Patient name and household chips check it too.
  - A blocked exit shows the hint snackbar and `Scrollable.ensureVisible` on the thumbs row.
  - Teleconsult, WhatsApp, SMS and the error screen's Skip are unchanged.
- [ ] **Step 4:** Add the string and translation; regenerate with `scripts/build_translations.py` as its header describes.
- [ ] **Step 5:** `flutter test` and `flutter analyze`. Expected: no new failures.
- [ ] **Step 6:** Commit `feat(visit): require a counselling rating on every Nth visit (#833)`.

---

### Task 4: Keep a rating and its message together

**Files:**
- Modify: `lib/core/telemetry/visit_content_dao.dart`, `visit_content_uploader.dart`
- Test: `test/core/telemetry/visit_content_dao_test.dart`; update the call at `visit_content_service_test.dart:75`

**Interfaces:**
- Produces: `Future<int> VisitContentDao.markUploaded(List<VisitContentEntry> sent, {DateTime? at})`

- [ ] **Step 1: Write the failing tests:**
  - `vote cast during upload stays pending`: read the row, record a vote, mark the earlier copy → still pending.
  - `summary written during upload stays pending`: same with `summaryEndAt`.
  - `unchanged row with null vote and summary is marked`: guards `IS` over `=`.
- [ ] **Step 2:** `flutter test test/core/telemetry/`. Expected: FAIL.
- [ ] **Step 3: Implement:** update where `id = ? AND helpfulness_vote IS ? AND summary_end_at IS ?`. The uploader passes the entries whose ids the server accepted.
- [ ] **Step 4:** Run again. Expected: PASS.
- [ ] **Step 5:** Commit `fix(telemetry): keep a rating pending until it is sent (#833)`. Ask `lw-security` to review this task.

---

## Before the PR
- [ ] `flutter build apk --debug`.
- [ ] Manual, with `COUNSELLING_RATING_EVERY_NTH=2`: online, airplane mode, reinstall then sync, teleconsult and back; a second same-day visit does not ask.
- [ ] Time the count on a low-end phone with a large history.
- [ ] Analytics is off in local builds (Firebase does not initialise), so events are checked by the tests only.
- [ ] `/lw-pr mobile 833`; two human reviews.

## Release dependency
The failed-history-download bug is a separate ticket and must be fixed before release.

## Ledger
Task commits were squashed before the first push.

| Task | lw-reviewer |
|---|---|
| 1 | Spec ✅ Approved (2 fix rounds) |
| 2 | Spec ✅ Approved |
| 3 | Spec ✅ Approved |
| 4 | Spec ✅ Approved; lw-security: no blocker |
| Final branch review | Spec ✅ Approved |
| Vaccine sheet fix (added after the final review) | 2 fix rounds |
