# Cotisation payments (CAL-17)

CalyMob opens the member's profile, active season and own payment records. It
calls `getCotisationPaymentOptions` for the one eligible period. The
`createCotisationPayment` callable checks that same policy, the authenticated
member's validity and any paid record in the active season before creating or
resending transfer instructions. Both callables run in `europe-west1`.

## Period and reference

The default period is `jan_dec`. Members who joined from 1 September through
31 December of the active season's start year use `sept_dec`. The join date
comes from `date_adhesion` or the legacy `date_inscription` alias and is
interpreted in Europe/Brussels. Under
`clubs/{clubId}/settings/cotisation_policy`, an admin can set
`septDecEnabled: false` or move the cutoff later within the season's
September–December window with `septDecStartDate: "YYYY-MM-DD"`.

Each new obligation has a deterministic ID and a unique
`+++COT-YYYY-JAN-<64 hex characters>+++` or
`+++COT-YYYY-SEP-<64 hex characters>+++` free-text bank reference. An
existing single pending record for the eligible period keeps its original
reference and transfer amount. A competing pending record for the season
requires club review before another request can be issued.

Concurrent requests acquire the same transactional delivery claim. On a
successful send, it clears and a 30-second resend cooldown applies. A delivery
attempt that fails or is interrupted can be retried after the two-minute
claim expires. Bank settlement and delivery through the external email
provider can still overlap if a transfer settles while the email is in flight.

## Superseded (CAL-17)

The member-chosen period, name-based references for newly issued QR codes, and
CalyMob's inferred accounting codes are superseded. CalyCompta now resolves the
account code when settling the bank receipt. Old references remain matchable.

## Deployment sequence

With approval, release the CalyCompta matcher first so it understands both
reference formats. Deploy `createCotisationPayment` and
`getCotisationPaymentOptions` before releasing the updated app. The existing
Firestore rules and single-field indexes cover these queries. Review legacy
awaiting-payment records before inviting members. Preserve references already
emailed, and resolve ambiguous or wrong-period records with the treasurer.
