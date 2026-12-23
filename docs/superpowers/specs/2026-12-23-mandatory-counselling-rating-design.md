# Mandatory counselling message rating: design

Jira LEAP-242. Parent Medtronic-LABS/leapwell#40, sub-issue #833. Size L. App, plus a server field (leapfrog-ai-service#130).
Status: **approved 2026-12-23.** History check passed on dev.
UX changed 2026-12-23 by the product owner: the disabled Save button, hint and scroll-to-thumbs are
replaced by a rating dialog.
Changed again 2026-12-23 (approved): a thumbs-down asks for a reason. See "Reason for a thumbs-down".

## Requirement
SKs rarely rate the Step 3 counselling message, so its quality cannot be measured. On every Nth visit
(default 5) the SK must tap thumbs up or down before leaving the result screen. It works offline, and
it must never trap the SK.

## Rule
Save & Go Home is always enabled. When a rating is owed, a way out opens a dialog that asks for it.

A rating is required when all of these are true:
- rating capture is on (`AppConfig.visitContentTelemetryEnabled`) and N > 0;
- the app knows the SK's practitioner id (`userFhirId`);
- this visit saved at least one assessment;
- the member had no visit from this SK today before this one, and has a counted one now (one that is in
  the visit total);
- the SK's visit total is above 0 and divisible by N;
- a non-blank message is on screen;
- no thumb has been tapped for this visit.

N is `COUNSELLING_RATING_EVERY_NTH`, default 5. Zero or less turns the rule off. The total is worked
out once, when Step 3 opens; a sync during Step 3 does not change the answer.

So no rating is asked for a second visit to the same member that day, when nothing was saved (every
programme withheld, or a vaccination-only visit with no dose), or when what was saved is not a counted
visit (only an excluded service, or a row not stamped with this SK).

"Had a visit today" is read **when the visit flow opens**, before anything is saved, and kept for that
flow. It does not depend on visit ids, so a sync that replaces this visit's rows later cannot change it.
"Has a counted one now" is the same check (`hasOwnVisitToday`), read again when Step 3 opens.

## Visit total
One visit is one member on one local date, from `member_assessment_history`, synced and unsynced.

```sql
SELECT COUNT(*) AS c FROM (
  SELECT DISTINCT
    COALESCE(NULLIF(TRIM(m.fhir_id), ''),
             NULLIF(TRIM(h.member_fhir_id), ''),
             'local:' || h.member_id) AS member_key,
    date(datetime(h.visit_date, 'localtime')) AS visit_day
  FROM member_assessment_history h
  LEFT JOIN members m ON m.id = h.member_id
  WHERE LOWER(TRIM(COALESCE(h.service_provided, ''))) NOT IN (<excluded>)
    AND h.practitioner_id = ?
)
WHERE member_key IS NOT NULL AND visit_day IS NOT NULL
```

- `<excluded>`: `enrollment` plus the existing `medicalReviewServices`, as bound arguments.
- Only rows stamped with this SK count. Unstamped rows can be other SKs' visits copied from the older
  village cache (`supplementFromAssessmentsTable`, `backfillFromLegacyAssessmentsTable`). This differs
  from the SK dashboard, which counts them.
- The member's current `fhir_id` is used first, so a member registered offline is not counted twice.
- The current visit's row is already written when Step 3 opens; nothing is added for it.

## Components
| Part | Change |
|---|---|
| `MemberAssessmentHistoryDao` | New `countOwnVisits({required String practitionerId})`, `hasOwnVisitToday(...)` (same filters and member key) and `isSavedOnDevice(String visitId)` (reuses `DeviceVisitIds`) |
| `AppConfig` | New `counsellingRatingEveryNth` |
| `lib/features/visit/rating/counselling_rating_gate.dart` | New. `hadVisitToday(patientId)`, called when the flow opens, and `isDue(visitId, patientId:, hadVisitToday:)`; holds the rule, no UI |
| `lib/features/visit/rating/counselling_rating_block.dart` | New `ChangeNotifier`: `due`, `target` (the message on screen and what its vote is stored under), `vote`, `savingVote`; `blocked` = due and shown and not rated |
| `lib/features/visit/rating/counselling_rating_dialog.dart` | New. Title, the message (scrolls when long), Dislike and Like with thumb icons; returns the vote or nothing |
| `lib/features/visit/rating/counselling_vote.dart` | New. The one vote path for the inline thumbs and the dialog: analytics, release, store, upload, feedback |
| `lib/main.dart` | Provide the gate |
| `visit_flow_screen.dart`, `visit_flow_header.dart` | Read the block at each exit |
| `app_strings.dart`, translations | Dialog title, Like and Dislike (`assets/translations/strings.json` and `scripts/manual_bangla.py`) |

Also changed for the reason: `VisitContentEntry`, the visit-content DAO and service, `app_database.dart`,
and a new `counselling_reason_dialog.dart`.

`_VisitFlowState` reads "had a visit today" when it opens, owns the block and passes it down. Exits read
`blocked` when tapped and, if it is set, open the dialog. The counselling card reports "shown" after its
first frame, and "rated" on a thumb tap or when a stored vote is restored. A blank message renders no card.
"Shown" is reported only once the thumbs are on screen and can be tapped. "Shown" is cleared when the
thumbs are removed from the screen (card gone), not when they are merely scrolled out of view: scrolling
must not release the block. The inline thumbs stay, and a vote made in the dialog shows on them.

The existing `helpfulVote` analytics event gets one parameter saying whether the rating was required,
so forced and voluntary votes can be compared without a server change.

One new analytics event records each gate decision: `due`, `not_due` or `failed`, with a reason code
and no ids or totals.

## Reason for a thumbs-down
A thumbs-down asks "What should be better?". One choice from a fixed list, then Submit. There is no
free text, which could carry patient data. The codes live beside `VisitContentHelpfulnessVote`.

| Code | Label |
|---|---|
| `not_relevant` | Not relevant to this patient |
| `incorrect` | Advice is wrong |
| `hard_to_understand` | Hard to understand |
| `too_long` | Too long |
| `other` | Other |

- **Rating required** (blocked), from the dialog's Dislike or the inline thumbs-down: the vote is recorded
  only when a reason is submitted. Closing the list records nothing and leaves the SK on the result
  screen; a held exit does not continue. After Submit the block is released, vote and reason are recorded,
  and the SK carries on as after a vote.
- **Voluntary**: the inline thumbs-down records the down vote at once, then shows the list. It can be
  closed without a choice. A submitted reason is then recorded.
- Like clears the stored reason. The reason is stored and sent only with a down vote. A second thumbs-down
  closed without a choice keeps the earlier reason.
- Both lists are dismissible, only one rating dialog is open at a time, and one shared path casts the vote.

**Storage and upload.** New `helpfulness_reason` column on the visit-content row (schema v66), sent as
`helpfulnessReason` in the existing payload. A reason change re-queues an uploaded row, and a reason
written during an upload keeps the row pending.

**Server (leapfrog-ai-service#130).** It must accept and store `helpfulnessReason`, and drop a stored
reason when a later upload says `up` (the app omits the field then). It must be deployed before this app
release, or the reason is silently lost.

The reason is not put on the `helpful_vote` analytics event: a voluntary vote is logged before its reason
is known.

A vote the device could not store shows "Could not save feedback". The SK still carries on.

## Ways out of Step 3
While blocked, each exit below that is held opens the dialog. After Like, or Dislike and a reason, the SK
carries on to where they were going. Closing the dialog (tap outside or back) stays on the result screen with nothing
saved, and the next try opens it again. A double tap opens one dialog and saves once.

| Exit | While blocked |
|---|---|
| Save & Go Home | Dialog; after the vote the save continues by itself |
| System back | Dialog, then the usual leave confirmation; check again after that confirmation |
| Patient name in the header | Dialog, then open the patient |
| Household member chips | Dialog, then open the member |
| Teleconsult, WhatsApp, SMS | Allowed; the SK returns to the same screen, still blocked |
| Error screen "Skip" | Allowed; there is no message |
| Bottom navigation, deep links | Not reachable from this screen |
| Lock overlay, biometric unlock | Returns to Step 3, still blocked |
| PIN unlock, password fallback, expired session, app kill | Leaves the visit, as today |

## Never trap the SK
- A gate error, a missing SK id, or a count or "visit today" read still running or failed means not
  required.
- Like, or a submitted reason, releases the block before the vote is saved, and no exit waits for it to be
  stored.

## Keep the rating and its message together
`VisitContentDao.markUploaded` marks by id only, so data written during an upload is marked as sent.
A thumb tap starts an upload and Save then writes the message text, which is now the normal order.
A row is marked sent only if the vote, reason, transcript time, summary start and summary end still match
what was sent.

## Offline, privacy and rollout
- No network call is added. Votes use the existing visit-content queue.
- The reason is a fixed code, not patient data. No free text is collected. Log the decision and its reason only, never totals or ids.
- One additive column (schema v66). No new permission or endpoint.
- Turning it off needs a new build and release (`COUNSELLING_RATING_EVERY_NTH=0`); there is no remote
  switch. Roll out in stages.
- `lw-security` reviews the upload change.

## Alternatives rejected
| Option | Why not |
|---|---|
| Count encounter ids | One per service on the server; the total jumps after sync |
| Count history rows | Counts services, not visits |
| Counter stored on the device | Resets on reinstall |
| Rebuild history when Step 3 opens | Slow, and can bring back visits a full sync removed |
| Block while the count is running | A stalled query would trap the SK |

## Known limits
- The total is low until history has synced.
- A failed history download is currently recorded as a success (`offline_sync_service.dart`), so the
  total can stay low until the next full sync. Fixing this is required for release.
- Some upgraded phones may have a short history table.
- The total drops if the SK's assigned villages change.
- A 5th visit with no message is skipped, not carried over.
- A visit saved while the SK id was unknown is not counted until the server returns it.
- If today's first visit to a member showed no message, a second one that day is not asked.
- A visit saved before midnight whose Step 3 opens after midnight is not asked.
- While the AI is still loading, system back and the patient name can leave without rating.
- PIN unlock, password fallback, an expired session or an app kill also skip the rating.

## Non-goals
Free-text feedback, a server-set interval, holding back the saved visit, surviving an app kill.

## Tests
- **Count:** several services on one day count once; days and members count separately; other SKs'
  and unstamped rows excluded; an evening visit at +06:00 lands on the right date; enrolment and medical review excluded; device row plus server copy
  counts once; offline-registered member counts once; numeric local id does not collide with a FHIR
  id; full history replacement keeps the total.
- **Gate:** multiples of N; N of 0 and below; capture off; no SK id; nothing saved; same member twice a
  day; this visit saved nothing that counts; this visit's rows replaced by server rows before Step 3
  (still due); first visit today had no message; count or "visit today" read throws an `Exception` or an
  `Error`; each decision emits its analytics event.
- **Step 3 widgets:** each held exit opens the dialog and carries on after a vote; the save continues
  after Like and after Dislike, also when storing fails or never finishes; closing the dialog keeps the
  screen and it reopens; no dialog when rated (inline or stored) or not due; a double tap opens one
  dialog and saves once; a dialog vote shows on the inline thumbs; a long message scrolls; a blank
  message and a count that never completes ask nothing; message arriving while the leave dialog is open;
  the analytics event says whether it was required.
- **Reason:** required vote recorded only on Submit, from the dialog and inline; closing records nothing
  and stays; voluntary down then list; Submit disabled until a choice; Like clears the reason; a dropped
  write shows the save-failed message; vote then summary without awaiting keeps both; v66 upgrade.
- **Upload:** a vote, reason or summary written during an upload stays pending.
- **Verify:** `flutter test`, `flutter analyze`, `flutter build apk --debug`.
- **Speed:** time the count once on a low-end phone with a large history.
- **Manual, N=2:** online, airplane mode, reinstall then sync, teleconsult and back.

## Real-build history check (2026-12-23, dev backend)
Checked on the dev backend: practitioner ids on synced history match `userFhirId` with no format
difference; rows from other practitioners are present, so the stamped-rows filter is needed. Not
checked on training or production.

## Decisions for the approver
| # | Question | Proposed |
|---|---|---|
| 1 | Failed history download recorded as success | File a separate bug; release waits for the fix |
| 2 | Upgraded phones with a short history table | Accept; a full sync corrects it |
| 3 | Second same-day visit on a multiple of N | **Decided:** does not ask again |
| 4 | Include the upload fix in this change | Yes |
| 5 | Mark mandatory ratings apart from voluntary ones | Analytics parameter only; raise with the product owner |
| 6 | Bangla wording of the dialog | Draft now, translator sign-off before release |
