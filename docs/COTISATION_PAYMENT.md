# Cotisation payments (CAL-17)

CalyMob opens the member's profile, active season and own payment records. It
calls `getCotisationPaymentOptions` for the one eligible period. The
`createCotisationPayment` callable checks that same policy, the authenticated
member's validity and any paid record in the active season before creating or
resending transfer instructions. Both callables run in `europe-west1`.

## Period and reference

The default period is `jan_dec`. Members who joined from 1 September through
31 December of the active season's start year can use `sept_dec`. The join
date comes from `date_adhesion` or the legacy `date_inscription` alias and is
interpreted in Europe/Brussels. A stored `membership_period: "jan_dec"`
takes precedence. An assigned `sept_dec` still requires an eligible join
date. The options callable returns `periodReason` to distinguish an assigned
standard period, an eligible join date, and an ineligible September assignment.
Under `clubs/{clubId}/settings/cotisation_policy`, an admin can set
`septDecEnabled: false` or move the cutoff later within the season's
September–December window with `septDecStartDate: "YYYY-MM-DD"`.

Each new obligation keeps a deterministic document ID and gets a random
10-character token from an alphabet that excludes `0/O/1/I/L`. The token
is reserved in the same Firestore transaction as payment creation, under
`clubs/{clubId}/cotisation_reference_tokens/{token}`, after checking for
an existing payment with that token. The free-text bank reference is
`+++COT-YYYY-JAN-<token>+++` or `+++COT-YYYY-SEP-<token>+++`. An
existing single pending record for the eligible period keeps its original
reference and transfer amount. A competing pending record for the season
requires club review before another request can be issued.

Concurrent requests acquire the same transactional delivery claim. On a
successful send, it clears and a 30-second resend cooldown applies. A delivery
attempt that fails or is interrupted can be retried after the two-minute
claim expires. Immediately before sending, a second Firestore transaction
checks that the payment is awaiting payment and the claim belongs to this
attempt. Settlement records `email_settled_during_handoff` if it finds an
email handoff in progress. A provider can still deliver an email already
being handed off when the bank receipt settles.

## Superseded (CAL-17)

The member-chosen period, name-based references, CAL-17's 64-character
reference format for new instructions, and CalyMob's inferred accounting
codes are superseded. Both legacy reference formats remain matchable.
CalyCompta resolves the account code when settling the bank receipt.

## Deployment sequence

With approval, release the CalyCompta matcher first so it understands all
three reference formats. Deploy `createCotisationPayment` and
`getCotisationPaymentOptions` before releasing the updated app. The existing
Firestore rules and default single-field indexes cover these queries. The
token reservation collection uses the Admin SDK only. Review legacy
awaiting-payment records before inviting members. Preserve references already
emailed, and resolve ambiguous or wrong-period records with the treasurer.
