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
   what kind of event it is (class or workshop, meetup or group, social or open night,
   talk or demo, something else), does it repeat, and a sign-up link. A class also gets
   asked whether it certifies anyone on a tool and its prerequisite; the other kinds
   don't see those questions (answers typed before switching away from class are dropped). The reviewers' checklist follows the kind too: the class
   lines only for a class, the 70/30 split only for a paid class, and for other paid
   events a line to agree where the money goes.
2. **The site saves it**, then emails events@ (the "Event requests to" setting) with
   every detail and a link to the request, and sends the person who asked a short receipt:
   the title, the date, their reference (`E0012`) and their **status link**
   (`/events/requests/<token>`). The receipt leaves out the description and the other
   long answers on purpose: anyone can type any email address into the form, so the
   receipt should not carry much of a stranger's text. Everything is on the status page.
3. **A reviewer takes it** (Event requests, in the Admin menu for admins or the Events menu for other reviewers). Their name goes on it so
   two people do not answer the same one. Anyone in the queue can still act on it, and
   Take it over moves it to them.
4. **The reviewer checks it**: the same day on the lab calendar, with anything that
   overlaps marked; a checklist (fits the mission, a cardholder can open, what people make
   or learn, certification, prerequisite, cost, the 70/30 split on paid classes); and a
   preview of how it will read on the calendar. They can tidy the wording with Edit
   details, write to the person who asked, or leave a note only reviewers see.
5. **Approve or "Not this time"** (a declined request needs a line on why). The person who
   asked gets an email either way. Emails to them go out while the page saves, so if one
   fails the page says so and the history notes it. Two clicks or two reviewers can't both
   decide the same request.
6. **On the calendar.** With a Google key set (below), approving puts it on the calendar
   at once. Without one, the page has an **Add to Google Calendar** button that opens
   Google with everything filled in; the reviewer picks the lab calendar, saves, and
   presses **Mark as on the calendar**. Approved requests not on the calendar stay on the
   morning list until they are.

The person who asked can, from the status link: see where it is, change it while it
waits, write to the reviewers (at any time, with or without a change), and withdraw it.
After a "not this time" or a withdrawal they can **change it and send it again**: it goes
back in the queue (to the reviewer who had it, if any) with its whole history, and the
3-day clock starts again from then. An optional note goes with any change. An approved
request can't be changed there (it may be on the calendar); they write to the reviewers
instead. Each of those goes to events@ by email (a change lists what changed; a request
sent again carries the whole request) and onto the request. They never see reviewers'
names or notes; lines read "a reviewer".

**Reopen** undoes a decision. Once an event is on the calendar, the page can't take it
off Google; remove it there by hand, then use **Reopen (taken off the calendar)**. With a
Google key, Reopen first checks the event is really gone, and if Google can't be asked
just then, it waits rather than guess.
**Edit details** on an event already on the calendar changes the request only; the page
says so, and the Google event has to be changed by hand too.

## The daily check

`bundle exec rails event_requests:daily`, run once each morning:

- sends events@ again any alert that did not go (the mail server was down), with the
  receipt the person who asked never got either;
- emails events@ the list of everything still open, oldest first; everything approved
  but not on the calendar whose date is still ahead; and every reply, change and
  withdrawal from the last day, a second copy in case one of those emails went missing
  (no email when there is nothing to list);
- sends anything open more than 3 days to the backup (the "Event requests backup"
  setting, for example the Secretary), once per request, with events@ copied.
- puts reviewers in the events@ group and takes former ones out, retrying anything
  that failed (only with `EVENTS_GROUP` set).

On production this is a Coolify scheduled task (not set up yet). Staging has no scheduled
tasks; run it by hand there.

## Who can do what

| | Can |
|---|---|
| Anyone | propose; with the status link, follow, change, write, withdraw |
| Event reviewer (a role an admin ticks on the member's profile) | the queue, everything on a request; gets events@ mail (below) |
| Admin | the same as a reviewer, but is not put in events@ unless also ticked as a reviewer |

Approve, decline and reopen also go in the audit log.

## Reviewers and the events@ group

With `EVENTS_GROUP` set, ticking **Event reviewer** on someone's profile puts their
members-site email in that Google Group, so they get everything sent to it. Unticking
takes it out. A changed email moves with them, and deleting the user takes them out. The
profile shows whether it worked; anything that failed is tried again by the daily check.

The site only takes out an address it put in, or found already there when that person
was ticked. People who were never ticked (the Board, say) stay, and so does any owner or
manager of the group, even if unticked (the profile says so). Admins can work the queue
but are not added to the group unless ticked as reviewers too.

Emails outside heatsynclabs.org (a Gmail address, say) work only if the group allows
external members. Since Google's 2026 group classes (rolled out by July 2026), a group
that does not is "internal" and refuses outside members, even from its owners; the
profile then shows Google's refusal. Whether Google takes an address with no Google
account at all is not documented; Google's reference says the member should be an
existing user or group.

## Settings

| Where | Setting | Meaning |
|---|---|---|
| Settings page | Event requests to | where new requests, replies and the daily list go. Default `events@heatsynclabs.org` (or `EVENTS_EMAIL`) |
| Settings page | Event requests backup | who gets requests open over 3 days. Empty: nobody (they are still marked on the list). Default `EVENTS_BACKUP_EMAIL` |
| Coolify | `GOOGLE_CALENDAR_ID` | the calendar approved events go on. Empty: reviewers add them by hand |
| Coolify | `GOOGLE_SERVICE_ACCOUNT_JSON` | a Google service account's JSON key (secret), as is or base64 encoded |
| Coolify | `EVENTS_GROUP` | the Google Group reviewers are kept in, e.g. `events@heatsynclabs.org`. Empty: managed by hand |

## Google setup

One service account and one key do both jobs. It acts only as itself: it can change
events on the one calendar shared with it, and the members of the one group it owns. It
has no admin role and no domain-wide delegation. HeatSync is on Google Workspace for
Nonprofits; nothing here needs a paid edition or a Cloud billing account (the Calendar
API's standard quota is free and needs no billing; Google does not say either way for
the Cloud Identity API, so if enabling it asks for billing, stop there and look again). Each part is
optional: without the calendar settings reviewers add events by hand, without
`EVENTS_GROUP` the group is managed by hand.

### 1. The service account (a super admin, once)

1. Admin console, Apps, Additional Google services: **Google Cloud** is on.
2. At console.cloud.google.com, signed in with a heatsynclabs.org super admin account,
   create a project **inside the heatsynclabs.org organization** (the project picker
   shows the organization; no billing account is needed). Inside the organization,
   Google counts the service account as internal, so it can own a group that takes no
   outside members.
3. APIs and services, Library: enable **Google Calendar API** and **Cloud Identity API**.
4. IAM and admin, Service accounts, Create. Give it a name (e.g. `members-site`); skip
   the optional role and access steps. Note its email (`...@PROJECT.iam.gserviceaccount.com`).
5. On the service account, Keys, Add key, Create new key, JSON. The file downloads once.
   - If Google says key creation is disabled: organizations made on or after May 3, 2024
     have the policy "Disable service account key creation" on by default. Nobody holds
     the role to change it by default. With the **organization** selected in the
     picker, IAM, Grant access: give yourself **Organization Policy Administrator**.
     Then with the **project** selected: Organization policies, find "Disable service
     account key creation" (`iam.disableServiceAccountKeyCreation`; check
     `iam.managed.disableServiceAccountKeyCreation` too, it may be the one shown),
     Manage policy, Override parent's policy, Add a rule, Enforcement **Off**, Set
     policy. This changes this one project only.
6. Keep the key file safe and put it only in Coolify. Delete it from the computer after.

### 2. The group

1. Admin console, Apps, Google Workspace, Groups for Business, Sharing settings: users
   can create groups (Google requires it for the Groups API). If reviewers will use
   outside emails, also turn on "Group owners can allow external members".
2. Directory, Groups, the group, Members, Add members: the service account's full email,
   Add to group. Then change its **Role** to **Owner** and Save. It has no mailbox, so
   in Google Groups (groups.google.com, the group, Members) set its subscription to
   **No email** if Google offers it.
3. The group's Access settings: **Who can manage members** includes owners, and the group
   is not locked (only admins change a locked group's members). For outside emails,
   **Allow external members in the group** on, for users and admins.
4. **Who can post**: for events@, it must take mail from `no-reply@heatsynclabs.org`, the
   site's sender (see Going to production). For a staging test group, "Anyone on the web"
   lets you test forwarding from any address.
5. Set `EVENTS_GROUP` in Coolify. On staging, a test group, never events@: staging loads
   production's users, and its ticks would change the real list.

### 3. The calendar

1. In Google Calendar, the calendar's Settings and sharing, Share with specific people:
   the service account's email, with **Make changes and see event details** (the older
   name was "Make changes to events"; "Make changes (see private events as free/busy)"
   works too). For staging, a test calendar, never the public lab calendar.
2. If the box won't offer a "Make changes" option, the service account counts as outside
   the domain and the Workspace setting is capping it: Admin console, Apps, Google
   Workspace, Calendar, General settings, external sharing for **secondary** calendars,
   set to "Share all information, and outsiders can change calendars". This applies to
   every secondary calendar in the domain (Google can't set it per group of users) and
   can take up to 24 hours. Try the share first; change this only if needed.
3. The calendar's ID is under Integrate calendar (`...@group.calendar.google.com`).
4. Set `GOOGLE_CALENDAR_ID` in Coolify.

### 4. Coolify and the check

1. Set `GOOGLE_SERVICE_ACCOUNT_JSON` on the app. The key can be pasted as the JSON file,
   or base64 encoded (`base64 -i key.json | tr -d '\n'`) if the editor mangles it.
   Redeploy.
2. In the app's terminal: `bundle exec rails event_requests:check_google`. It changes
   nothing and prints, for the calendar and the group, either "ok" or what is wrong in
   words (wrong ID, not shared, read-only, not an owner, API not enabled, bad key).
3. `bundle exec rails event_requests:sync_group` puts people already ticked in the group
   now instead of the next morning.

### Testing on staging

Staging mail stays on the box (Mailpit, `http://172.22.110.200:8025`, lab network
only), with one exception for this feature: event request mail goes out for real when
every address on it is in `EVENT_MAIL_REAL_TO` and `EVENT_MAIL_SMTP_USER` and
`EVENT_MAIL_SMTP_PASSWORD` are set ([Configuration](configuration.md)). List only the
test group and your own addresses. Staging's alerts go to the test group
(`EVENTS_EMAIL` defaults to it there). Anything addressed elsewhere (a real host in
production's data, a member's password reset) still lands in Mailpit, and the site's
log says which way each event email went. Requests you make for testing should use a
listed address as the contact email.

Once production's Settings page has been saved, staging's copy of it says events@, and
the alerts go to Mailpit again. Set **Event requests to** on staging's Settings page to
the test group after each deploy.

- Tick only your own profile. Staging has production's members; ticking anyone else puts
  their real email in the test group.
- Every staging deploy reloads the database, and the site forgets who it put in the
  group. Test without redeploying in between, and empty the test group by hand after.
- Once production has reviewers, staging's copy of them says they are in the group (they
  are, in events@, not the test group). The site leaves them alone unless their tick or
  email changes on staging, so don't change them there.

### On the calendar

Each event gets a fixed id from its request, so sending it twice never makes two events.
If Google already has that id (a try that timed out but went through, or an event taken
off and approved again), the site writes the request over it and puts it back, so the
calendar always matches the request.
Repeats go over as a rule (every week, every 2 weeks, once a month on the same week and
day, with an end date if given); "something else" goes over as one date and the reviewer
sets the repeat in Google. Who asked, their email and phone never go on the calendar. The calendar text starts with
the cost and sign-up lines, then the description with any tags taken out, because
heatsynclabs.org reads the first "$" amount and sign-up link it finds.
If Google refuses, the request is still approved, a note says why, and the Add to Google
Calendar button is there.

## Going to production

Production does not run migrations itself, and the new code reads `users.events_reviewer`
on every signed-in page. If the code went live before the migration, every signed-in page
and every sign-in would fail until someone ran it. So it goes in two steps:

1. Merge only the two migrations (`db/migrate/20261204120000_create_event_requests.rb`,
   `db/migrate/20261204130000_add_events_group_to_users.rb`) to `main`. Nothing uses them
   yet. Once it deploys, run `bundle exec rails db:migrate` in production's terminal.
2. Merge the rest of the feature to `main`.

Then set the Coolify scheduled task (`bundle exec rails event_requests:daily`, each
morning), the two settings on the Settings page, and the Google settings above, with the
real lab calendar and events@.

Before relying on email, check these on production with a first test request (staging
can try them with the test group, see Testing on staging, but through its own login):

- **events@ is a Google Group**, not a user's alias (Admin console, Directory, Groups).
  Only a group can be kept in step with the reviewer role.
- **The alert reaches events@.** The site sends from `no-reply@heatsynclabs.org`
  through production's Gmail SMTP login, which may send it as that login's own address
  unless no-reply@ is set up as a "Send mail as" address there. Either way the group's
  **Who can post** must accept it.
- **Reply reaches the person who asked.** The alerts carry their address as Reply-To.
  Set the group's **Post replies to** (Google Groups, group settings, Email options) to
  "A recipient that the sender chooses", then reply to a test alert. If the reply goes to
  the group instead, reviewers write from the request page (which keeps the history).

## In the code

| Part | Files |
|---|---|
| The request, its history | `app/models/event_request.rb`, `app/models/event_request_activity.rb` |
| Public form and status link | `app/controllers/event_proposals_controller.rb`, `app/views/event_proposals/` |
| The queue | `app/controllers/event_requests_controller.rb`, `app/views/event_requests/` |
| Email | `app/mailers/event_request_mailer.rb`, `app/views/event_request_mailer/`, `app/jobs/event_request_alert_job.rb` |
| Daily check | `app/models/event_request/daily_check.rb`, `lib/tasks/event_requests.rake` |
| Calendar | `app/models/event_request/calendar_entry.rb`, `app/models/google_calendar_client.rb` |
| The events@ group | `app/models/event_reviewer_group.rb`, `app/models/google_group_client.rb`, `app/jobs/event_reviewer_group_job.rb` |
| Google sign-in | `app/models/google_service_account.rb` |
| Tests | `test/integration/event_requests_test.rb`, `test/models/event_reviewer_group_test.rb` |

Spam: a hidden field only scripts fill in; a form sent in under 4 seconds, or more than a
day after it was loaded, is sent back to check; and 5 saved requests an hour from one
address (forms sent back with a mistake don't count). The address is the one Cloudflare
passes on, believed only when the request really came from one of Cloudflare's addresses
(`app/models/cloudflare_network.rb`; Cloudflare publishes the list at
https://www.cloudflare.com/ips/ and it rarely changes). The server also answers people who
skip Cloudflare and go straight to the lab's address; they are counted by their own address.
Text people type is shown as text on every page, never as links or pictures.
Migration `20261204120000` adds the two tables and the `events_reviewer` role;
`20261204130000` adds what the site put in the events@ group.
