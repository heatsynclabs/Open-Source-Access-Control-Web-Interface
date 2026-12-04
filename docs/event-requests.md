# Event requests

Anyone can propose an event at the lab, member or not, on the site's public form. The
lab's event reviewers answer them from a shared queue. It replaces the Google Form that
emailed events@ and was then typed into the calendar by hand.

The aim: no request is lost because one person missed one email. Every request is
saved before any email goes out, everyone in the queue sees it, and the daily check
keeps reminding events@ until each one is answered.

## How a request moves

1. **Someone fills in the form** at `/events/propose` (linked in the footer and on the
   Calendar page). No account is needed. Same questions as the old Google Form, plus:
   does it repeat, a sign-up link, does it certify anyone on a tool, and the prerequisite.
2. **The site saves it**, then emails events@ (the "Event requests to" setting) with a
   link to the request, and sends the person who asked a receipt with their reference
   (`E0012`) and a **status link** (`/events/requests/<token>`).
3. **A reviewer takes it** (Event requests in the Events menu). Their name goes on it so
   two people do not answer the same one. Anyone in the queue can still act on it, and
   Take it over moves it to them.
4. **The reviewer checks it**: the same day on the lab calendar, with anything that
   overlaps marked; a checklist (fits the mission, a cardholder can open, what people make
   or learn, certification, prerequisite, cost, the 70/30 split on paid classes); and a
   preview of how it will read on the calendar. They can tidy the wording with Edit
   details, write to the person who asked, or leave a note only reviewers see.
5. **Approve or "Not this time"** (a declined request needs a line on why). The person who
   asked gets an email either way.
6. **On the calendar.** With a Google key set (below), approving puts it on the calendar
   at once. Without one, the page has an **Add to Google Calendar** button that opens
   Google with everything filled in; the reviewer picks the lab calendar, saves, and
   presses **Mark as on the calendar**. Approved requests not on the calendar stay on the
   morning list until they are.

The person who asked can, from the status link: see where it is, change it while it
waits, write to the reviewers (it goes to events@ and onto the request), and withdraw it.
They never see reviewers' names or notes; lines read "a reviewer".

## The daily check

`bundle exec rails event_requests:daily`, run once each morning:

- sends events@ again any alert that did not go (the mail server was down);
- emails events@ the list of everything still open, oldest first, and everything
  approved but not on the calendar (no email when nothing is waiting);
- sends anything open more than 3 days to the backup (the "Event requests backup"
  setting, for example the Secretary), once per request, with events@ copied.

On production this is a Coolify scheduled task (not set up yet). Staging has no scheduled
tasks; run it by hand there.

## Who can do what

| | Can |
|---|---|
| Anyone | propose; with the status link, follow, change, write, withdraw |
| Event reviewer (a role an admin ticks on the member's profile) | the queue, everything on a request |
| Admin | the same as a reviewer |

Approve, decline and reopen also go in the audit log.

## Settings

| Where | Setting | Meaning |
|---|---|---|
| Settings page | Event requests to | where new requests, replies and the daily list go. Default `events@heatsynclabs.org` (or `EVENTS_EMAIL`) |
| Settings page | Event requests backup | who gets requests open over 3 days. Empty: nobody (they are still marked on the list). Default `EVENTS_BACKUP_EMAIL` |
| Coolify | `GOOGLE_CALENDAR_ID` | the calendar approved events go on |
| Coolify | `GOOGLE_SERVICE_ACCOUNT_JSON` | a Google service account's JSON key (secret) |

### Putting events on Google Calendar automatically

1. In a Google Cloud project the lab owns, turn on the Google Calendar API and create a
   service account. Create a JSON key for it.
2. In Google Calendar, share **one** calendar with the service account's email, with
   "Make changes to events". It gets no other access. For staging, use a test calendar,
   never the public lab calendar.
3. Set `GOOGLE_CALENDAR_ID` and `GOOGLE_SERVICE_ACCOUNT_JSON` on the app in Coolify and
   redeploy.

Each event gets a fixed id from its request, so sending it twice never makes two events.
Repeats go over as a rule (every week, every 2 weeks, once a month on the same week and
day, with an end date if given); "something else" goes over as one date and the reviewer
sets the repeat in Google. Who asked, their email and phone never go on the calendar.
If Google refuses, the request is still approved, a note says why, and the Add to Google
Calendar button is there.

## In the code

| Part | Files |
|---|---|
| The request, its history | `app/models/event_request.rb`, `app/models/event_request_activity.rb` |
| Public form and status link | `app/controllers/event_proposals_controller.rb`, `app/views/event_proposals/` |
| The queue | `app/controllers/event_requests_controller.rb`, `app/views/event_requests/` |
| Email | `app/mailers/event_request_mailer.rb`, `app/views/event_request_mailer/`, `app/jobs/event_request_alert_job.rb` |
| Daily check | `app/models/event_request/daily_check.rb`, `lib/tasks/event_requests.rake` |
| Calendar | `app/models/event_request/calendar_entry.rb`, `app/models/google_calendar_client.rb` |
| Tests | `test/integration/event_requests_test.rb` |

Spam: a hidden field only scripts fill in, a form sent in under 4 seconds is refused, and
5 requests an hour from one address. Migration `20261204120000` adds the two tables and
the `events_reviewer` role.
