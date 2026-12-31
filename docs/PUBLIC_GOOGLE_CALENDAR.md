# Public Google calendar

Club activities are copied one way: Firestore → Google Calendar → club website.
Nothing is read back from Google.

- **What is shown:** `operations` of type `evenement` with status `ouvert` or
  `ferme`. Pool sessions are not included (Jan, 2026-12-31).
- **Fields:** title, start, end, place and description. Organiser and
  participants are never sent; e-mail addresses, phone numbers and bank accounts
  in free text are replaced by `[…]`.
- **Poster or PDF:** the activity's info document (`info_document`) is linked in
  the description, so it is public. Internal attachments
  (`documents_justificatifs`) and card photos are never sent.
- **Changes:** `onOperationWrittenSyncCalendar` handles each change.
  `reconcilePublicCalendar` repairs anything missed, every hour. Cancelled,
  deleted and draft activities disappear. Past activities are not added.
- **Manual events:** only events with our private marker (`source=calycompta`)
  are changed or deleted. Manual edits to our own events are overwritten.

## Access

Service account `calypso-agenda@calycompta.iam.gserviceaccount.com` runs both
functions. It has no key. Project roles: `datastore.viewer`,
`eventarc.eventReceiver`, `logging.logWriter`, plus `run.invoker` on these two
services only. It reaches a calendar only when the owner shares it with
"Make changes to events".

## Switch on or off

Document `clubs/calypso/settings/public_calendar`:

```json
{ "enabled": true, "calendar_id": "<calendar id>" }
```

Without this document, or with `enabled: false`, nothing is sent. Switching off
leaves the existing events in the calendar.
