# Offline NABA for ANC: manual device test script

Checks the offline ANC care plan end to end on a real Android device. Use fake
patients only (a test tenant); never real patient data, and never paste real
hostnames or tokens into notes or tickets.

## Setup

- A debug or internal build, with the spice_next_ai server that serves
  `get_guideline_packs` (including `offlineEnabled`).
- A test SK account on a test tenant, with fake pregnant-woman patients whose
  gestational ages cover week 10 (T1), 20 (T2), 32 (T3), 36 (35+), and one with
  no LMP (unknown GA). Ask the test lead which patients are seeded.
- `adb logcat` open, filtered on `GuidelinePacks` and `NABA`.
- Know the three signals:
  - **Log line** after a successful pack refresh:
    `[GuidelinePacks] refresh: updated=N unchanged=M failed=K` (counts only).
  - **Banner** at the top of Step 3 (Summary): today's offline text. For the
    offline guideline plan it ends with ` · <pack version>` (for example
    ` · 2026.2`). Today's basic template shows the same text with no version.
  - **WhatsApp preview** card on Step 3: the family message. Offline plans write
    it in Bangla (the checklist lines are the approved Bangla), whatever the app
    language is.

## 1. Fresh install, offline

1. Install the build, turn on airplane mode, open the app and sign in with a
   previously cached account (or skip to step 2 if this is impossible; a fresh
   install cannot sign in offline).
2. If you can reach a visit: Step 3 shows the basic template: banner without a
   version, and the old rule-based message.

Expected: no crash; behaviour identical to before this feature.

## 2. Online login downloads the pack

1. Turn airplane mode off. Sign in as a **new SK on this device** (fresh install or
   a different test SK). Only this path forces a refresh at login.
2. In logcat, within a few seconds of login:
   `[GuidelinePacks] refresh: updated=N unchanged=0 failed=0`, where N is the
   number of packs on the server (five today: ANC, NCD, PNC, pregnancy outcome,
   immunization; the app asks for all of them).

A returning SK who signs in with PIN or biometrics does not force a refresh: the
sync after sign-in refreshes only when the last refresh is older than the server's refresh interval
(NABA Settings "Offline Guidance Refresh (hours)", default 6 h).

Expected: all packs updated. If you see `failed` above 0 or a
`[GuidelinePacks] refresh:` line with a kind (`network`, `unauthorized`,
`rateLimited`, `badResponse`, `schemaTooNew`), note the kind and stop.

## 3. Airplane mode at each stage

The checklist contents below are paraphrases of the pack text, not its exact
wording; compare against the pack for exact lines.

For each patient, start an ANC visit, fill Step 2, switch airplane mode ON
before opening Step 3, then open Step 3.

| Patient | Expected on Step 3 |
|---|---|
| T1 (about week 10) | Banner ends with the pack version. WhatsApp preview has the T1 checklist (folic acid, rest, avoid heavy work, extra meals). |
| T2 (about week 20) | Banner with version. T2 checklist (6 check-ups, TT vaccine, baby movements). |
| T3 (about week 32) | Banner with version. T3 checklist (ultrasound and doctor check-up, rest, baby movements). |
| Week 35+ (about 36) | Banner with version. All 21 checklist lines in the preview (T3 items plus newborn care, newborn danger signs and colostrum). |
| Unknown GA | Banner with version. No trimester checklist; the preview lists danger signs and birth-preparation lines (plan for a facility, savings, blood group, transport). |

For each: no guideline pictures appear; the Follow-up card and "Save & Go Home"
still work; tapping Send via WhatsApp opens the message with the same Bangla
text.

Also check, on one patient: switch the app language to English and reopen Step 3.
The WhatsApp preview must stay in Bangla; the banner and buttons follow the app
language.

## 4. Findings and referral

On a T2 patient, repeat step 3 with: high BP (150/95), a danger sign (vaginal
bleeding), and low haemoglobin (6).

Expected: the offline plan still shows; the preview adds the danger-sign lines
(including "go to the nearest hospital immediately"); the referral card keeps
Step 2's wording and reasons, unchanged. Risk-assessment and examination lines
(for example the "140/90 is high BP" statement) are not in the family message.

## 5. Registration-only visit

Register a new pregnant woman (profile only, no ANC assessment) and open Step 3
in airplane mode.

Expected: offline plan with banner and version; no trimester checklist; the
preview has no risk-assessment lines.

## 6. Reconnect

1. Turn airplane mode off. Trigger a sync (pull to refresh or reopen the app).
2. In logcat, no `[GuidelinePacks] refresh:` summary line appears within the refresh interval
   (default six hours) of the last refresh (the call is skipped), or, if it ran and nothing changed on
   the server, it reads `updated=0 unchanged=N` (N = number of packs, five today).

Expected: no repeated download of unchanged packs. `updated` above 0 means a
pack changed on the server.

## 7. Server switch off

1. In the server's NABA Settings, clear **Offline Guidance Enabled** and save.
2. Make the phone pick up the change. A normal returning-SK sign-in does not
   bypass the refresh-interval throttle, so do one of:
   - clear the app's data and sign in again (a new-device login forces a refresh);
   - sign in as a different test SK (this wipes local data and forces a refresh);
   - or wait for a sync after the refresh interval (the server setting, default six hours; that is the
     propagation time while online).
3. Turn airplane mode on, open Step 3 for an ANC patient.

Expected: the basic template (banner without a version, old message). Turn the
setting back on, refresh the same way, and confirm the offline plan returns.

## 8. Analytics (debug builds)

Events are fixed vocabulary only. The `ai_summary_generated` event reports, in its
`result` parameter:

- `success` for an online AI plan,
- `offline_guideline` for the offline guideline plan,
- `offline_template` for the basic template.

Check each case above against the analytics debug view or logcat.

## Record

Note the build, device, patient labels (not names), and for each section pass or
fail, with the log line or a screenshot for any failure. Screenshots must not show
real patient data.
