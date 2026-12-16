# CALY-COT-001: member category choice

Members can change between `membre_1ere` and `membre_2e`; instructors can
change between `instructeur_oa` and `instructeur_2e`. The callable enforces the
same pairs against the current member record and only uses the active season's
configured price. All other categories retain their existing tariff.

A change replaces an unpaid request with a new payment and bank reference. The
old request is retained as `superseded`; a receipt using it is sent to the
CalyCompta treasurer review queue. Previously sent emails and transfers cannot
be recalled. The screen tells members to use only the latest request.

If bank-confirmed payments for the same period are recorded, their amounts are
subtracted from the new price only when both bank mirrors prove the same
receipt, amount and member link. The supplement records those payment IDs;
CalyCompta rechecks the underlying receipts at settlement. Repeated receipt IDs
or incomplete evidence require club review. A lower price or an equal-price change to another category
also requires review; no automatic refund is attempted. A
validity date alone does not establish how much was paid. When the new request
is settled, CalyCompta updates the member category, unless someone changed it
in the meantime, in which case the bank receipt is sent to review. A member
returning to their paid category can cancel an open supplement; a later receipt
against that superseded request also goes to review. Supplement receipts are
settled but their accounting and LIFRAS allocation require treasurer review.
The callable rejects stale client payment lists, amounts and cancellation intents.

This change is based on the unmerged CAL-17 and CAL-17b changes in **both**
repositories. It depends on their atomic bank matching, short references,
eligibility policy, accounting settings, deployment order, and unresolved
pre-deployment decisions described in `COTISATION_PAYMENT.md`. It must not be
released as an independent app-only change. Existing and late bank receipts,
including transfers initiated before replacement, need review before rollout.
