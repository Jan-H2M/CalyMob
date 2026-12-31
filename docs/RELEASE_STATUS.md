# CalyMob — current release status (source of truth)

_Last updated: 2026-12-31. Live store queries always take precedence over this dated document._

## How `settings/app_version` is published (updated 2026-12-01)

The **"Publier la version"** button (previous behaviour, superseded) wrote the
version of the device that pressed the button (`PackageInfo.fromPlatform()`)
into Firestore. That approach required the admin to have the exact release
build installed and published the device's installed version rather than
verifying what was actually live on both stores.

**Current behaviour** (PR #277, ported onto this `main`-based release branch):
the card is now a **"Synchroniser la version"** button, visible only to
`jan@h2m.ai`. When pressed it:

1. Fetches the live iOS version via the iTunes Lookup API
   (`https://itunes.apple.com/lookup?id=6755293289&country=be`).
2. Fetches the live Android version by parsing the Play Store HTML
   (`https://play.google.com/store/apps/details?id=club.caly.calymob&hl=en`).
3. If either fetch fails, the sync is aborted and a French error message names
   the failing store — no Firestore write occurs.
4. Writes `min(iosVersion, androidVersion)` (semver lowest) so users on the
   platform with the older build are not nagged before their build is live.
5. Source field is `calymob_admin_sync` (was `calymob_admin_publish`).
6. `minSupportedVersion`, `forceRefresh: false`, and `message: null` are
   preserved as before.

**Firestore rules (superseded 2026-12-01):** the 2026-11-29 note that the
`settings/app_version` write restriction was not yet deployed is no longer
current. The rule (`request.auth.token.email == 'jan@h2m.ai'`) was deployed
to production project `calycompta` on 2026-12-01 at 07:15:11 Europe/Brussels
(release `cloud.firestore`, ruleset
`6af55368-0344-48a9-a276-c921808b4511`). The read rule is unchanged: all
signed-in users can still read `settings/app_version`. This app release does
not redeploy Firestore rules and does not write `settings/app_version`.

## Release candidate — 1.31.7 (567)

1.31.6 (566) is live on both stores (App Store since 2026-12-24, Google Play
since 2026-12-23). 1.31.7 adds to 1.31.6: PR #312 (bonnet image matching
selected colour in boutique), PR #314 (white text on coloured buttons for
readability), and PR #315 (clearer honorary-member cotisation page). PR #313
(September tariff billing fix for Cloud Functions) is in the repository but was
already deployed separately and is not part of the app binary. Build 567
reserved after Xcode Cloud build 566.

Jan's instruction, 2026-12-31 15:54 Europe/Brussels: "ja dat mag maar als op
de Mac Mini, want de MacBook Pro gaat direct dicht." — both platforms, upload +
submit, without device test (owner-waived). French notes:
« Boutons plus lisibles, page « Ma cotisation » plus claire pour les membres
d'honneur, et photo du bonnet selon la couleur choisie dans la boutique. »

No Cloud Functions, Firestore rules or `settings/app_version` changes.

**Submitted 2026-12-31:** Android uploaded to Google Play as draft via Fastlane
supply, then promoted to production (status=completed, rollout 100%). iOS
submitted for App Store Review via Fastlane deliver (build 567 from Xcode Cloud
run edec886b, automatic release enabled). Both stores received the approved
fr-FR release notes; iOS also received nl-NL notes. Code review: approved with
non-blocking remarks, 32 changed files, +360/−69 lines, no security issues.
Tests: flutter +903 ~1, functions 864/864, release gate 32/32. Device test:
owner-waived.

## Release candidate — 1.31.6 (566)

Xcode Cloud run 565 (`86766ae5-5daf-4114-a280-1b4ca815810c`, source
`297b969`) failed only in the test action: `pod install` in
`ci_post_clone.sh` hit CocoaPods CDN "SSL connect error" timeouts on
2026-12-23 at 15:04 Europe/Brussels. Build 565 is consumed and was never
uploaded to a store. 566 is the network-flake retry: identical to 565 except
the build number. Same French notes, same approvals (section below).

## Release candidate — 1.31.6 (565)

1.31.5 (564) is live on both stores (App Store since 2026-12-20). 1.31.6 adds
to it, in the app binary: PR #306 (guests added while editing a registration
get their instalment lines), PR #307 (the organiser's on-screen payment QR
carries the unique payment code issued by `prepareEventPaymentQr`, with the
previous communication as fallback) and PR #304 (the update check bypasses
Apple's lookup cache). PR #308 is Cloud Functions only and was deployed
separately on 2026-12-23. Xcode Cloud's latest run was 564; this candidate
reserves build 565.

Jan's instructions, 2026-12-23 Europe/Brussels: 13:08 "Kan je daarna ervoor
zorgen dat de nieuwe versie online komt in de twee App Stores"; 13:19 "Dat was
een ja voor beiden, hè." (submission to both stores, and without a device
test); 14:54 "Oké, je hebt mijn akkoord voor verder te doen. Zet er vaart
achter" (the combined French notes below, and deploying `appUpdateNudge`).
On 2026-12-21 he had required PR #304 in the next release. French notes:
« Paiement des événements : chaque QR code porte désormais un code de paiement
unique, et les invités ajoutés après l'inscription reçoivent leur plan de
paiement. Vérification des mises à jour corrigée : l'application voit
désormais la dernière version publiée sur l'App Store. » There was no device
or simulator test of this candidate.

## Release candidate — 1.31.5 (564)

1.31.4 (563) was built but never submitted to any store. On 2026-12-19 at
22:12 Europe/Brussels Jan tested event removal on 1.31.3 (iOS) and reported
that the small bin icon in the detail app bar was almost invisible; he asked
for a clear button inside the edit screen, at the bottom near the status, and
had said at 22:05 to stop the store submission if something still had to
change. 1.31.5 replaces the app-bar bin with a full-width « Supprimer
l'événement » button under the status in the edit screen; the removal checks
(no active registrations, confirmation) are unchanged. Otherwise identical to
1.31.4. Same French notes.

## Release candidate — 1.31.4 (563)

1.31.3 (562) was approved by Apple and went live on the App Store on
2026-12-19 at 21:17 Europe/Brussels; `settings/app_version` was set to 1.31.3
at 21:41 (minSupportedVersion 1.30.10 since the same evening). Android never
received 1.31.3: Google Play stays on 1.31.2 until this release.

1.31.4 adds to 1.31.3: the date-driven festive home screen layer (PR #299),
its automatic light version for slow phones (PR #300), and nothing else in the
app. PR #301 (Cloud Function `appUpdateNudge`, deployed separately on
2026-12-19) is in the repository but not part of the app binary. Xcode Cloud's
latest run was 562; this candidate reserves build 563.

Jan's instruction, 2026-12-19 19:09 Europe/Brussels: "ok en mag je direct
firebase aanpassen voor het versie nummer en de nieuwe versie naar de stores
zenden doe alles op de mac mini die blijft aan staan". French notes used:
« Modifier le lieu d'un événement, supprimer un événement sans inscriptions,
et un écran d'accueil aux couleurs des fêtes. » He saw the festive layer in
the iOS simulator that evening; there was no other device test.

## Release candidate — 1.31.3 (562)

Source: `main` at 1.31.2 (561, live on both stores since 2026-12-17) plus
PR #298: event owners can change the dive location of an existing event and
remove an event that has no active registration. Xcode Cloud's latest run was
561; this candidate reserves build 562. No Cloud Functions change. Jan approved
on 2026-12-19 10:19 Europe/Brussels ("ja") merging PR #298 and submitting
1.31.3 to both stores with the French notes « Modifier le lieu d'un événement
existant. Supprimer un événement sans inscriptions. ». Separately approved in
the same message, not part of the app release: porting the Jan-only
`settings/app_version` write rule to CalyCompta `main` (commit `e6fabdd`); it
had been deployed from `dev` on 2026-12-01 and was overwritten by the
2026-12-15 rules deploy from `main`.

## Release candidate — 1.31.2 slim (561)

The slim candidate uses the live 1.31.1 app code plus PR #294's installment
due-date display. PR #293 (payment-plan visibility changes) is backed out in
full. Build 560 was consumed; this candidate uses build 561. Release review,
store submission and Firestore publication are not implied by this note.

## Store state — 1.31.2 (560) release in progress (2026-12-17)

- **Live before this release:** 1.31.1 (559) on the App Store (`READY_FOR_SALE`,
  released automatically after approval on 2026-12-16 20:51 Europe/Brussels) and
  Google Play production (versionCode 559). Firestore `settings/app_version` was
  set to 1.31.1 on 2026-12-17 (backup and undo script in
  `/Volumes/MacMiniData/dev-scratch/firestore-backups/` on the Mac Mini).
- **Release source:** `main` = `0d67e26` (PR #293 missing-status payment plans and
  PR #294 event installment due dates) plus the version bump commit `24e7ae5`
  (1.31.2+560) and these store notes, merged to `main` via PR #296.
- **Not in this release:** the dev-only follow-ups `da49e96` ("Allow only verified
  open guest installments for paid members") and `f813d42` ("Block unmatched
  historical installment lines") from PR #295. They were written and reviewed
  against the DEV backend during the dev port and are not on `main`.
- **Public notes (fr-FR / nl-NL):** installment due dates for activities are now
  shown; payment-plan follow-up improved.
- **Jan's approval:** 2026-12-17 09:02 Europe/Brussels ("Ok doe maar") for building
  via Xcode Cloud and Android, submitting to both stores and, once live, setting
  `settings/app_version` to 1.31.2.

## Store state — 1.30.10 live (verified 2026-12-01, superseded 2026-12-17)

- **App Store live:** 1.30.10 (556) is `READY_FOR_SALE`. There is no editable
  or in-review version. The live build came from `main` merge commit
  `f6fb702bfa9eb9771b9b5a8586874921016ffcc5` via Xcode Cloud run
  `31861760-870c-4bd8-9cfb-320928807e16`; App Store Connect build
  `8cc23ab2-27c1-463a-843d-b7c6ccd43572` is `VALID`.
- **Google Play:** the public production storefront shows version 1.30.10
  (page updated 2026-11-27). Live production versionCode is confirmed again
  before the 1.30.11 upload.
- **Next reservation:** this release branch records **1.30.11+557**. Xcode
  Cloud's latest completed run is 556 (`SUCCEEDED`); build 557 is the next
  product-wide number. The public notes are generic stability improvements and
  do not mention the Jan-only store-sync button.
- **Backend/data scope:** no Firebase deployment or Firestore write belongs to
  this release. The `settings/app_version` document and `minSupportedVersion`
  are left unchanged.

## Store state as of 2026-11-24 (superseded 2026-12-01)

- **App Store live:** 1.30.5 (latest verified public version before this release).
- **Google Play production:** versionCode 553 at 100%, completed on
  2026-11-24 at 19:18 Europe/Brussels. The signed AAB came from `main` merge
  commit `391e2c7f8bc0112cdaa26a78cdcd1914dbc8b7c3` and includes the redesigned
  reimbursement request form from PR #261 plus security PR #263.
- **App Store review:** 1.30.9 (555) is `WAITING_FOR_REVIEW`, verified on
  2026-11-24 at 20:43 Europe/Brussels. App Store Connect version ID
  `2732204f-6fb4-4965-9f1a-90147513c69d` has build ID
  `29915fb3-7437-4e10-a78e-4302afb79859` attached, with
  `usesNonExemptEncryption=false` and `releaseType=AFTER_APPROVAL` (automatic
  release after Apple's approval). It was built from exact `main` commit
  `6a1e5acb3c7a297c5a26205af4a08eb01c01be43` by Xcode Cloud run
  `74a65fb1-3315-4b65-8a01-b3e0f8aca06d`; both Test and Archive actions
  succeeded and the build is `VALID`. No TestFlight group assignment was used.
- **Release notes:** French and Dutch metadata describe the new type-first
  reimbursement form, optional activity link and expected-amount check. The
  App Store historically had only French base metadata, so the Dutch listing
  retains its Dutch release notes while its required description, keywords and
  support URL were copied unchanged from the live French 1.30.5 listing.
- **Backend/data scope:** no Firebase deployment or Firestore write belongs to
  this store release.

## iOS build flow (current)
1. iOS builds are produced **only via Xcode Cloud** (App Store Connect → Xcode Cloud).
   Local Fastlane/Transporter uploads and Codemagic are no longer used for iOS.
2. Internal TestFlight builds are not App Store eligible; start an App Store
   build for anything that will be submitted for review.
3. Create or update the App Store version in App Store Connect, attach the build,
   publish French and Dutch notes, answer the required declarations, then submit
   for review with automatic release after approval.
4. Store submission, backend deploys and rules deploys each need Jan's explicit approval.

## Build-number source of truth

- Xcode Cloud is the live product-wide counter; build 556 was verified `VALID`
  on 2026-12-01. `scripts/bump_version.sh` reads it and reserves exactly the
  next number. (Previous note that build 555 was the latest verified counter
  is superseded.)
- `scripts/run_fastlane.sh` and both platform Fastfiles re-read the live counters before every store mutation and
  fails clearly if local source is neither the matching latest build nor its exact next
  reservation.
- External schema-v2 release manifests record the live counter and, for iOS, the exact
  successful cloud run ID, source commit, linked App Store build ID, status, version,
  build and workflow. No local IPA can satisfy the iOS gate.
- `ci_scripts/xcode-cloud-workflow.json` is documentation-only snapshot data, never an
  applyable workflow definition.

## Xcode Cloud manual-start recovery record

Before authorizing `main` for the 1.30.9 (553) build on 2026-11-24, workflow
`D11B66EC-6E95-43A4-B345-727D1992D72A` had this exact
`manualBranchStartCondition`. Restore this JSON to return to the previous branch
scope after the release if desired:

```json
{
  "source": {
    "isAllMatch": false,
    "patterns": [
      { "pattern": "dev", "isPrefix": false },
      { "pattern": "codex/mob-xcode-cloud-20261016", "isPrefix": false },
      { "pattern": "codex/joint-bug-build-20261028", "isPrefix": false },
      { "pattern": "codex/release-next-1.29.0-missions-1101", "isPrefix": false }
    ]
  }
}
```

`main` remains appended to that condition. The workflow was unlocked only for
the condition update and was locked again before the builds started.

Build 553 failed because the cloud test script still named six test files that
were not present on `main`; PR #266 removed only those stale arguments and
reserved build 554. Build 554 then failed only in the test action after three
CocoaPods CDN timeouts; PR #267 reserved the permitted network-flake retry as
build 555. Build 555 succeeded and is the build submitted above.

## Historical documents
`APP_STORE_PUBLICATIE.md`, `docs/MOBILE_RELEASE_QUEUE.md`, `docs/RELEASE_GATE.md`
(Fastlane mapping) and `docs/PUBLICATION_REPORT_2026-01-21.md` describe earlier
releases and the older Fastlane flow. Keep them for history; do not follow them
for iOS uploads.
