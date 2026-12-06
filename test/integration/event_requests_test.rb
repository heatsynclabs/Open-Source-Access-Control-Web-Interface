require "test_helper"
require "minitest/mock"

# Event requests end to end: the public form, the status link, the reviewers'
# queue, the emails, and the daily check. Google is replaced by a fake.
class EventRequestsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  class FakeGoogle
    attr_reader :bodies

    def initialize(fail_with: nil)
      @fail_with = fail_with
      @bodies = []
    end

    def insert_event(body)
      raise GoogleCalendarClient::Error, @fail_with if @fail_with
      @bodies << body
      { "id" => body[:id], "htmlLink" => "https://calendar.google.com/event?eid=abc" }
    end
  end

  def member(admin: false, reviewer: false)
    user = User.new(name: "Test Reviewer", email: "#{SecureRandom.hex(6)}@example.invalid", password: "password",
                    orientation: Date.current - 30, postal_code: "85201", current_skills: "x",
                    desired_skills: "x", marketing_source: "x", admin: admin, events_reviewer: reviewer)
    user.define_singleton_method(:send_new_user_email) {}
    user.save!
    user
  end

  def form_fields(overrides = {})
    {
      contact_name: "Ada Host", contact_email: "Ada@Example.com", contact_phone: "480-555-0100",
      event_type: "class", title: "Intro to Soldering", starts_on: (Date.current + 14).to_s, start_time: "19:00", duration_hours: "2",
      host_needed: "false", cost_nonmember: "25", cost_member: "20", minimum_age: "10-18", max_participants: "8",
      description: "Make a blinky badge and learn to solder.", repeats: "once", certifies_on: "", prerequisites: "None",
      registration_url: "https://guestlist.co/events/123",
    }.merge(overrides)
  end

  def started(seconds_ago = 30)
    Rails.application.message_verifier(:event_proposal).generate(Time.current.to_f - seconds_ago)
  end

  def propose(overrides = {}, started_at: started, website: nil)
    post event_proposals_path, params: { event_request: form_fields(overrides), started: started_at, website: website }.compact
  end

  def saved_request(overrides = {})
    request = EventRequest.new(form_fields(overrides).merge(contact_email: "ada@example.com", host_needed: false))
    request.save!
    request.log!("submitted", request.contact_name)
    request
  end

  setup do
    Rails.cache.clear
    ActionMailer::Base.deliveries.clear
    Setting.event_requests_to = "events@heatsynclabs.org"
    Setting.event_requests_backup = ""
  end

  test "anyone can open the form, signed in or not, and it says hosts need not be members" do
    get new_event_proposal_path
    assert_response :success
    assert_includes response.body, "You don&#39;t need to be a member to host"
    assert_includes response.body, "Ticket cost, non-members"

    sign_in member
    get new_event_proposal_path
    assert_includes response.body, "Test Reviewer"
  end

  test "a request is saved first, then events@ and the person who asked are emailed" do
    assert_difference -> { EventRequest.count } => 1 do
      assert_enqueued_with(job: EventRequestAlertJob) { propose }
    end
    request = EventRequest.last
    assert_redirected_to event_proposal_path(request.public_token)
    assert_equal "submitted", request.status
    assert_equal "ada@example.com", request.contact_email
    assert_equal %w[submitted], request.activities.map(&:kind)
    assert_nil request.alerted_at

    # Right after sending: a box with the page's own link, a copy button, and where it was emailed.
    follow_redirect!
    assert_select ".event-sent input[readonly][value=?]", event_proposal_url(request.public_token)
    assert_select ".event-sent button", text: /Copy link/
    assert_select ".event-sent", text: /ada@example.com/
    # Only once: coming back to the page later shows no box.
    get event_proposal_path(request.public_token)
    assert_select ".event-sent", count: 0

    perform_enqueued_jobs
    mails = ActionMailer::Base.deliveries
    assert_equal [["events@heatsynclabs.org"], ["ada@example.com"]], mails.map(&:to)
    assert_equal ["ada@example.com"], mails.first.reply_to
    assert_includes mails.first.subject, request.reference
    assert_includes mails.first.body.to_s, "/event_requests/#{request.id}"
    assert_includes mails.last.body.to_s, "/events/requests/#{request.public_token}"
    assert request.reload.alerted_at
  end

  test "if the mail server is down the request stays and is marked for the daily check" do
    propose
    request = EventRequest.last
    EventRequestMailer.stub(:new_request, ->(_r) { raise IOError, "mail server down" }) do
      perform_enqueued_jobs
    end
    assert_nil request.reload.alerted_at
    assert_includes request.activities.map(&:kind), "alert_failed"

    travel 1.hour do
      EventRequest::DailyCheck.run
    end
    assert request.reload.alerted_at
    assert ActionMailer::Base.deliveries.any? { |m| m.subject.start_with?("Event request #{request.reference}") }
    receipt = ActionMailer::Base.deliveries.find { |m| m.to == ["ada@example.com"] }
    assert_includes receipt.body.to_s, "/events/requests/#{request.public_token}"
  end

  test "the hidden field and a form sent too fast save nothing" do
    assert_no_difference -> { EventRequest.count } do
      propose({}, website: "http://spam.example")
      assert_redirected_to event_proposal_sent_path
      propose({}, started_at: started(1))
      assert_response :unprocessable_entity
      propose({}, started_at: "forged")
      assert_response :unprocessable_entity
    end
  end

  test "the public form checks its answers" do
    assert_no_difference -> { EventRequest.count } do
      propose({ starts_on: (Date.current - 1).to_s, start_time: "7pm", contact_phone: "", registration_url: "javascript:alert(1)" })
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Date is in the past"
    assert_includes response.body, "Start time should be a time like 19:00"
    assert_includes response.body, "Phone number can&#39;t be blank"
    assert_includes response.body, "Sign-up link should start with https://"
  end

  test "the status link shows the request, takes changes while open, and hides reviewer names and notes" do
    request = saved_request
    reviewer = member(reviewer: true)
    request.update!(reviewer: reviewer, status: "in_review")
    request.log!("taken", reviewer)
    request.log!("note", reviewer, "secret reviewer note")

    get event_proposal_path(request.public_token)
    assert_response :success
    assert_includes response.body, "Intro to Soldering"
    assert_includes response.body, "A reviewer is looking at it"
    refute_includes response.body, "Test Reviewer"
    refute_includes response.body, "secret reviewer note"

    patch event_proposal_path(request.public_token), params: { event_request: { start_time: "18:30" } }
    assert_redirected_to event_proposal_path(request.public_token)
    assert_equal "18:30", request.reload.start_time
    assert_match "Start time: 19:00 -> 18:30", request.activities.last.body
    perform_enqueued_jobs
    changed = ActionMailer::Base.deliveries.last
    assert_equal ["events@heatsynclabs.org"], changed.to
    assert_equal "Ada Host changed #{request.reference}: Intro to Soldering", changed.subject
    assert_includes changed.body.to_s, "Start time: 19:00 -> 18:30"

    patch event_proposal_path(request.public_token), params: { event_request: { status: "approved", reviewer_id: reviewer.id + 1, title: "Mine now" } }
    assert_equal "in_review", request.reload.status
    assert_equal reviewer, request.reviewer

    get event_proposal_path("not-a-real-token-at-all-0000")
    assert_response :not_found
  end

  test "the person who asked can write back and withdraw" do
    request = saved_request
    post reply_event_proposal_path(request.public_token), params: { body: "Can we do 6 pm instead?" }
    perform_enqueued_jobs
    mail = ActionMailer::Base.deliveries.last
    assert_equal ["events@heatsynclabs.org"], mail.to
    assert_includes mail.body.to_s, "Can we do 6 pm instead?"

    post withdraw_event_proposal_path(request.public_token), params: { reason: "Moved away" }
    assert_equal "withdrawn", request.reload.status
    perform_enqueued_jobs
    withdrawn = ActionMailer::Base.deliveries.last
    assert_equal "Ada Host withdrew #{request.reference}: Intro to Soldering", withdrawn.subject
    assert_includes withdrawn.body.to_s, "Moved away"
  end

  test "after a no, the person who asked can change it and send it again with a note" do
    request = travel_to(10.days.ago) { saved_request(starts_on: (Date.current + 14).to_s) }
    reviewer = member(reviewer: true)
    request.update!(reviewer: reviewer, status: "declined", decided_by: reviewer, decided_at: 9.days.ago, escalated_at: 8.days.ago)

    get event_proposal_path(request.public_token)
    assert_includes response.body, "Change it and send it again"
    get edit_event_proposal_path(request.public_token)
    assert_response :success
    assert_includes response.body, "Note to the reviewers"

    patch event_proposal_path(request.public_token),
          params: { event_request: { title: "Intro to Soldering, shorter" }, note: "Made it an hour and dropped the fee." }
    assert_redirected_to event_proposal_path(request.public_token)
    request.reload
    assert_equal "in_review", request.status
    assert_equal reviewer, request.reviewer
    assert_nil request.decided_at
    assert_nil request.escalated_at
    refute request.overdue?
    assert_equal "today", request.waiting_text
    assert_equal %w[resubmitted reply], request.activities.last(2).map(&:kind)
    perform_enqueued_jobs
    mail = ActionMailer::Base.deliveries.last
    assert_equal "Ada Host sent again #{request.reference}: Intro to Soldering, shorter", mail.subject
    assert_includes mail.body.to_s, "Made it an hour and dropped the fee."
    assert_includes mail.body.to_s, "Event title: Intro to Soldering -> Intro to Soldering, shorter"
    assert_includes mail.body.to_s, "Make a blinky badge"

    # Approved: changes go through the reviewers, not the form.
    request.update!(status: "approved", decided_by: reviewer, decided_at: Time.current)
    patch event_proposal_path(request.public_token), params: { event_request: { title: "Sneaky" } }
    assert_equal "Intro to Soldering, shorter", request.reload.title
    get event_proposal_path(request.public_token)
    refute_includes response.body, "send it again"
  end

  test "a withdrawn request can be sent again as it was" do
    request = saved_request
    post withdraw_event_proposal_path(request.public_token)
    patch event_proposal_path(request.public_token), params: { event_request: { title: request.title } }
    assert_equal "submitted", request.reload.status
    assert_equal "Nothing changed.", request.activities.where(kind: "resubmitted").last.body
  end

  test "only event reviewers and admins see the queue" do
    get event_requests_path
    assert_redirected_to new_user_session_path

    sign_in member
    get event_requests_path
    assert_redirected_to root_path

    request = saved_request
    %i[take approve decline publish reopen note message].each do |action|
      post url_for(controller: "event_requests", action: action, id: request.id, only_path: true), params: { body: "x", by_hand: 1 }
      assert_redirected_to root_path
    end
    patch event_request_path(request), params: { event_request: { title: "Hijacked" } }
    assert_redirected_to root_path
    assert_equal ["submitted", "Intro to Soldering"], [request.reload.status, request.title]

    sign_in member(reviewer: true)
    get event_requests_path
    assert_response :success

    sign_in member(admin: true)
    get event_requests_path
    assert_response :success
  end

  test "take, check, approve and add by hand without a Google key" do
    request = saved_request
    reviewer = member(reviewer: true)
    sign_in reviewer

    LabCalendar.stub(:between, []) do
      get event_requests_path
      assert_includes response.body, request.reference
      post take_event_request_path(request)
      assert_equal reviewer, request.reload.reviewer
      assert_equal "in_review", request.status

      post checklist_event_request_path(request), params: { items: %w[mission cost bogus] }
      assert_equal %w[cost mission], request.reload.checklist.keys.sort
      assert_equal "Test Reviewer", request.checklist["mission"]["by"]

      post approve_event_request_path(request), params: { body: "See you there" }
      assert_equal "approved", request.reload.status
      assert_equal reviewer, request.decided_by
      refute request.on_calendar?
      get event_request_path(request)
      assert_includes response.body, "calendar.google.com/calendar/render?action=TEMPLATE"

      post publish_event_request_path(request), params: { by_hand: 1 }
      assert request.reload.on_calendar?
      assert_equal reviewer, request.published_by
    end

    perform_enqueued_jobs
    host_mails = ActionMailer::Base.deliveries.select { |m| m.to == ["ada@example.com"] }
    assert_equal ["Your event is approved: Intro to Soldering", "Your event is on the calendar: Intro to Soldering"], host_mails.map(&:subject)
    assert_includes host_mails.first.body.to_s, "See you there"
    assert AuditEvent.where(event_type: "event_request.approve", target_id: request.id).exists?
  end

  test "approving with a Google key puts it on the calendar once" do
    request = saved_request(repeats: "monthly")
    sign_in member(reviewer: true)
    google = FakeGoogle.new
    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, google) do
        post approve_event_request_path(request)
      end
    end
    request.reload
    assert request.on_calendar?
    assert_equal "https://calendar.google.com/event?eid=abc", request.google_event_url
    body = google.bodies.sole
    assert_equal "Intro to Soldering", body[:summary]
    assert_match(/\ARRULE:FREQ=MONTHLY;BYDAY=-?\d[A-Z]{2}\z/, body[:recurrence].first)
    assert_includes body[:description], "Cost: $25 ($20 for members)"
    refute_includes body[:description], "ada@example.com"
    assert_includes request.activities.map(&:kind), "published"

    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, google) { post approve_event_request_path(request) }
    end
    assert_equal 1, google.bodies.size
    assert_equal 1, request.activities.where(kind: "approved").count
    assert_equal 1, ActionMailer::Base.deliveries.count { |m| m.subject.start_with?("Your event is approved") }
  end

  test "a Google failure still approves and leaves the by-hand button" do
    request = saved_request
    sign_in member(reviewer: true)
    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, FakeGoogle.new(fail_with: "Google answered 403: forbidden")) do
        post approve_event_request_path(request)
      end
    end
    assert_equal "approved", request.reload.status
    refute request.on_calendar?
    assert_match "403", flash[:notice]
  end

  test "declining needs a note for the person who asked" do
    request = saved_request
    sign_in member(reviewer: true)
    post decline_event_request_path(request), params: { body: "" }
    assert_equal "submitted", request.reload.status
    post decline_event_request_path(request), params: { body: "That night is full; try a Tuesday?" }
    assert_equal "declined", request.reload.status
    perform_enqueued_jobs
    assert_includes ActionMailer::Base.deliveries.last.body.to_s, "try a Tuesday"

    post reopen_event_request_path(request)
    assert request.reload.open?
  end

  test "an event on the calendar reopens only once someone took it off there" do
    request = saved_request
    reviewer = member(reviewer: true)
    request.update!(status: "approved", decided_by: reviewer, decided_at: Time.current, published_at: Time.current, published_by: reviewer)
    sign_in reviewer
    post reopen_event_request_path(request)
    assert_equal "approved", request.reload.status
    post reopen_event_request_path(request), params: { removed: 1 }
    request.reload
    assert request.open?
    refute request.on_calendar?
    assert_equal "Taken off the calendar.", request.activities.last.body
  end

  test "someone else's request is not taken over by accident" do
    request = saved_request
    first = member(reviewer: true)
    request.update!(reviewer: first, status: "in_review")
    sign_in member(reviewer: true)
    post take_event_request_path(request)
    assert_equal first, request.reload.reviewer
    post take_event_request_path(request), params: { confirm: 1 }
    refute_equal first, request.reload.reviewer
  end

  test "a daily list that won't send doesn't stop the backup email" do
    old = travel_to(4.days.ago) { saved_request(title: "Old one").tap { |r| r.update_columns(alerted_at: Time.current) } }
    Setting.event_requests_backup = "secretary@heatsynclabs.org"
    line = EventRequestMailer.stub(:daily, ->(*) { raise IOError, "mail server down" }) { EventRequest::DailyCheck.run }
    assert_includes line, "daily list not sent (IOError)"
    assert ActionMailer::Base.deliveries.any? { |m| m.to == ["secretary@heatsynclabs.org"] }
    assert old.reload.escalated_at
  end

  test "the daily check lists what is waiting and sends anything over 3 days to the backup once" do
    old = travel_to(4.days.ago) { saved_request(title: "Old one").tap { |r| r.update_columns(alerted_at: Time.current) } }
    fresh = saved_request(title: "New one")
    fresh.update_columns(alerted_at: Time.current)
    Setting.event_requests_backup = "secretary@heatsynclabs.org"

    EventRequest::DailyCheck.run
    daily = ActionMailer::Base.deliveries.find { |m| m.to == ["events@heatsynclabs.org"] }
    assert_equal "Event requests: 2 waiting, 1 over 3 days", daily.subject
    assert_operator daily.body.to_s.index("Old one"), :<, daily.body.to_s.index("New one")
    escalation = ActionMailer::Base.deliveries.find { |m| m.to == ["secretary@heatsynclabs.org"] }
    assert_includes escalation.body.to_s, old.reference
    assert_equal ["events@heatsynclabs.org"], escalation.cc
    assert old.reload.escalated_at

    ActionMailer::Base.deliveries.clear
    EventRequest::DailyCheck.run
    assert ActionMailer::Base.deliveries.none? { |m| m.to == ["secretary@heatsynclabs.org"] }

    EventRequest.update_all(status: "declined")
    ActionMailer::Base.deliveries.clear
    EventRequest::DailyCheck.run
    assert_empty ActionMailer::Base.deliveries

    past = saved_request(title: "Last week")
    past.update_columns(status: "approved", starts_on: Date.current - 7, alerted_at: Time.current)
    ended = saved_request(title: "Ended weekly")
    ended.update_columns(status: "approved", repeats: "weekly", starts_on: Date.current - 60, repeat_until: Date.current - 1)
    EventRequest::DailyCheck.run
    assert_empty ActionMailer::Base.deliveries
    ahead = saved_request(title: "Still weekly")
    ahead.update_columns(status: "approved", repeats: "weekly", starts_on: Date.current - 60, repeat_until: nil)
    EventRequest::DailyCheck.run
    still = ActionMailer::Base.deliveries.sole.body.to_s
    assert_includes still, "Still weekly"
    refute_includes still, "Last week"
    refute_includes still, "Ended weekly"
    ahead.update_columns(status: "declined")
    ActionMailer::Base.deliveries.clear

    fresh.log!("reply", fresh.contact_name, "Is the laser free that night?")
    EventRequest::DailyCheck.run
    daily = ActionMailer::Base.deliveries.sole
    assert_equal "Event requests: 1 message from the people who asked", daily.subject
    assert_includes daily.body.to_s, "Is the laser free that night?"
  end

  test "the calendar entry speaks the website's language and repeat rules" do
    request = saved_request(starts_on: "2027-01-28", repeats: "monthly", repeat_until: "2027-06-30")
    entry = EventRequest::CalendarEntry.new(request)
    assert_equal "FREQ=MONTHLY;BYDAY=4TH;UNTIL=20270701T065959Z", entry.rrule
    assert_match(/\Ahslreq[0-9a-v]+t[0-9a-v]+\z/, entry.google_id)
    event = LabCalendar::Event.new(id: "x", title: entry.title, description: entry.description, location: "", starts_at: request.starts_at,
                                   ends_at: request.ends_at, all_day: false, repeating: true)
    assert_equal "$25", event.cost
    assert_equal "https://guestlist.co/events/123", event.registration_url

    request.repeats = "every_2_weeks"
    request.repeat_until = nil
    assert_equal "FREQ=WEEKLY;INTERVAL=2", entry.rrule
    request.starts_on = Date.new(2027, 1, 29) # the fifth Friday
    request.repeats = "monthly"
    assert_equal "FREQ=MONTHLY;BYDAY=-1FR", entry.rrule

    free = EventRequest::CalendarEntry.new(saved_request(cost_nonmember: "0", cost_member: ""))
    assert_includes free.description, "Free"
    assert_includes free.add_link, "ctz=America%2FPhoenix"
  end

  test "costs in words are kept, and free for members reads right" do
    cases = {
      ["25", "20"] => "$25 ($20 for members)",
      ["25", "0"] => "$25 (free for members)",
      ["25", ""] => "$25",
      ["pay what you can", ""] => "pay what you can",
      ["$10 suggested", "free"] => "$10 suggested (free for members)",
      ["0", ""] => "Free",
      ["Free", "n/a"] => "Free",
      ["", "15"] => "$15 for members",
    }
    cases.each do |(non, mem), text|
      assert_equal text, EventRequest.new(cost_nonmember: non, cost_member: mem).cost_text, [non, mem].inspect
    end
    worded = EventRequest::CalendarEntry.new(saved_request(cost_nonmember: "pay what you can", cost_member: ""))
    assert_includes worded.description, "Cost: pay what you can"
  end

  test "markup sent on the form shows as text, and names in messages are escaped" do
    request = saved_request(description: %(Come build. <img src="https://tracker.example/x.gif"> <a class="btn primary" href="https://phish.example">Approve</a>))
    first = member(reviewer: true)
    first.update_columns(name: "<b>Bold</b>")
    request.update!(reviewer: first, status: "in_review")
    sign_in member(reviewer: true)
    LabCalendar.stub(:between, []) do
      get event_request_path(request)
    end
    refute_includes response.body, %(<img src="https://tracker.example)
    refute_includes response.body, %(<a class="btn primary" href="https://phish.example")
    assert_includes response.body, "&lt;img"

    post take_event_request_path(request)
    follow_redirect!
    assert_includes response.body, "&lt;b&gt;Bold&lt;/b&gt; has this one"

    get event_proposal_path(request.public_token)
    refute_includes response.body, %(<img src="https://tracker.example)
  end

  test "a yes or no sent empty is a no, and too many requests from one place wait an hour" do
    propose({ host_needed: "", dates_flexible: "" })
    assert_equal [false, false], [EventRequest.last.host_needed, EventRequest.last.dates_flexible]

    EventRequest.update_all(submitted_ip: "127.0.0.1")
    4.times { saved_request.update_columns(submitted_ip: "127.0.0.1") }
    assert_no_difference -> { EventRequest.count } do
      propose
    end
    assert_response :too_many_requests

    travel 61.minutes do
      assert_difference(-> { EventRequest.count }, 1) { propose }
    end
  end

  test "a form left open past a day asks to be sent again" do
    token = Rails.application.message_verifier(:event_proposal).generate(Time.current.to_f, expires_in: EventProposalsController::FORM_LASTS)
    travel 2.days do
      assert_no_difference(-> { EventRequest.count }) { propose({}, started_at: token) }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "This form was open a long time"
  end

  test "the Google client reads both kinds of error and puts a sent-before event back" do
    client = GoogleCalendarClient.new(calendar_id: "test@group.calendar.google.com", key_json: "{}")
    reply = lambda do |klass, code, body|
      klass.new("1.1", code, "").tap { |r| r.instance_variable_set(:@body, body); r.instance_variable_set(:@read, true) }
    end
    token_error = reply.(Net::HTTPBadRequest, "400", { error: "invalid_grant", error_description: "Invalid JWT Signature." }.to_json)
    google = client.instance_variable_get(:@google)
    assert_equal "invalid_grant: Invalid JWT Signature.", google.error_text(token_error)
    api_error = reply.(Net::HTTPForbidden, "403", { error: { code: 403, message: "Forbidden" } }.to_json)
    assert_equal "Forbidden", google.error_text(api_error)

    calls = []
    google.define_singleton_method(:request) do |verb, path, body = nil|
      calls << [verb, path, body]
      verb == :post ? reply.(Net::HTTPConflict, "409", "{}") : reply.(Net::HTTPOK, "200", { id: "hslreq1", htmlLink: "https://calendar.google.com/x" }.to_json)
    end
    event = client.insert_event({ id: "hslreq1", summary: "New time" })
    assert_equal "https://calendar.google.com/x", event["htmlLink"]
    assert_equal [:post, :put], calls.map(&:first)
    assert calls.last[1].end_with?("/events/hslreq1"), calls.last[1]
    assert_equal "confirmed", calls.last[2][:status]
    assert_equal "New time", calls.last[2][:summary]

    google.define_singleton_method(:request) { |*| reply.(Net::HTTPOK, "200", "<html>not json</html>") }
    assert_raises(GoogleCalendarClient::Error) { client.insert_event({ id: "hslreq1" }) }
  end

  test "any kind of event can be proposed, and the checklist fits the kind" do
    get new_event_proposal_path
    EventRequest::EVENT_TYPES.each_value { |label, _hint| assert_includes response.body, label }
    refute_match(/checked="checked"[^>]*event_type|event_type[^>]*checked="checked"/, response.body)

    propose({ event_type: "meetup", title: "Phoenix Rust meetup", cost_nonmember: "0", cost_member: "",
              certifies_on: "", prerequisites: "" })
    meetup = EventRequest.order(:id).last
    assert_equal "meetup", meetup.event_type
    assert_equal "Meetup or group", meetup.event_type_label
    keys = meetup.checklist_items.keys
    assert_includes keys, "about"
    refute_includes keys, "certifies"
    refute_includes keys, "split"
    refute_includes keys, "money"

    klass = saved_request
    assert_includes klass.checklist_items.keys, "certifies"
    assert_includes klass.checklist_items.keys, "split"
    refute_includes klass.checklist_items.keys, "about"

    paid_social = saved_request(event_type: "social")
    assert_includes paid_social.checklist_items.keys, "money"

    sign_in member(reviewer: true)
    get event_request_path(meetup)
    assert_includes response.body, "Meetup or group"
    post checklist_event_request_path(meetup), params: { items: %w[mission certifies] }
    assert_equal %w[mission], meetup.reload.checklist.keys

    assert_not EventRequest.new(event_type: "rave").tap(&:validate).errors[:event_type].empty?
  end

  test "the calendar check asks Google what the key may do there" do
    client = GoogleCalendarClient.new(calendar_id: "test@group.calendar.google.com",
                                      key_json: { client_email: "bot@x.iam.gserviceaccount.com" }.to_json)
    google = client.instance_variable_get(:@google)
    answer = lambda do |role|
      Net::HTTPOK.new("1.1", "200", "").tap { |r| r.instance_variable_set(:@body, { accessRole: role, items: [] }.to_json); r.instance_variable_set(:@read, true) }
    end
    google.define_singleton_method(:request) { |*| answer.("writer") }
    assert_includes client.check, "can make changes to"
    google.define_singleton_method(:request) { |*| answer.("writerWithoutPrivateAccess") }
    assert_includes client.check, "can make changes to"
    google.define_singleton_method(:request) { |*| answer.("reader") }
    error = assert_raises(GoogleCalendarClient::Error) { client.check }
    assert_includes error.message, "has reader access"
    google.define_singleton_method(:request) do |*|
      Net::HTTPNotFound.new("1.1", "404", "").tap { |r| r.instance_variable_set(:@body, '{"error":{"message":"Not Found"}}'); r.instance_variable_set(:@read, true) }
    end
    error = assert_raises(GoogleCalendarClient::Error) { client.check }
    assert_includes error.message, "is shared with this address"
  end

  test "the calendar text leads with cost and sign-up, without tags" do
    request = saved_request(description: %(Bring $5 for parts. <a href="https://elsewhere.example">More</a> Tom & Jerry.))
    text = EventRequest::CalendarEntry.new(request).description
    assert text.start_with?("Cost: $25 ($20 for members)"), text
    refute_includes text, "<a"
    assert_includes text, "Tom & Jerry"
    event = LabCalendar::Event.new(id: "x", title: "t", description: text, location: "", starts_at: request.starts_at,
                                   ends_at: request.ends_at, all_day: false, repeating: false)
    assert_equal "$25", event.cost

    assert_equal "&lt;b&gt;", EventRequest::CalendarEntry.new(saved_request(description: "&lt;b&gt;")).description.lines.last.strip
  end

  test "a closed request can't be taken, and a by-hand publish says nothing odd to the host" do
    request = saved_request
    reviewer = member(reviewer: true)
    request.update!(status: "approved", decided_by: reviewer, decided_at: Time.current)
    sign_in reviewer
    post take_event_request_path(request)
    assert_nil request.reload.reviewer
    post publish_event_request_path(request), params: { by_hand: 1 }
    post publish_event_request_path(request), params: { by_hand: 1 }
    assert_equal 1, request.activities.where(kind: "published").count
    mail = ActionMailer::Base.deliveries.select { |m| m.to == ["ada@example.com"] }.sole
    refute_includes mail.body.to_s, "by hand"
  end

  test "an approval that reached Google after a timeout is found before Reopen" do
    request = saved_request
    reviewer = member(reviewer: true)
    request.update!(status: "approved", decided_by: reviewer, decided_at: Time.current)
    google = Object.new
    google.define_singleton_method(:find_event) { |id| { "id" => id, "status" => "confirmed", "htmlLink" => "https://calendar.google.com/y" } }
    sign_in reviewer
    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, google) { post reopen_event_request_path(request) }
    end
    request.reload
    assert_equal "approved", request.status
    assert request.on_calendar?
    assert_equal "https://calendar.google.com/y", request.google_event_url
  end

  test "every page opens for a request in every state" do
    reviewer = member(reviewer: true)
    states = [
      {},
      { status: "in_review", reviewer: reviewer },
      { status: "approved", decided_by: reviewer, decided_at: Time.current },
      { status: "approved", decided_by: reviewer, decided_at: Time.current, published_at: Time.current, published_by: reviewer, google_event_url: "https://calendar.google.com/z" },
      { status: "declined", decided_by: reviewer, decided_at: Time.current },
      { status: "withdrawn", decided_at: Time.current },
    ]
    requests = states.map { |attrs| saved_request(repeats: "weekly", repeat_until: Date.current + 60).tap { |r| r.update!(attrs) } }
    requests.first.update_columns(starts_on: Date.current - 2)
    sign_in reviewer
    LabCalendar.stub(:between, ->(_) { raise LabCalendar::Unavailable }) do
      %w[open calendar approved closed all].each do |tab|
        get event_requests_path(tab: tab)
        assert_response :success, tab
      end
      requests.each do |r|
        [event_request_path(r), edit_event_request_path(r), event_proposal_path(r.public_token)].each do |path|
          get path
          assert_response :success, "#{r.status} #{path}"
        end
      end
    end
    get event_request_path(requests.first)
    assert_includes response.body, "Its date has passed"
    assert_includes response.body, "until #{(Date.current + 60).strftime('%b')}"
    get event_request_path(requests[3])
    assert_includes response.body, "Reopen (taken off the calendar)"
    get edit_event_request_path(requests[3])
    assert_includes response.body, "It is on the calendar already"
  end

  test "reopen checks Google really took it off, and a second publish try tells nobody twice" do
    request = saved_request
    reviewer = member(reviewer: true)
    request.update!(status: "approved", decided_by: reviewer, decided_at: Time.current, published_at: Time.current, google_event_id: "hslreqx")
    live = Object.new
    live.define_singleton_method(:find_event) { |id| { "id" => id, "status" => "confirmed" } }
    sign_in reviewer
    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, live) { post reopen_event_request_path(request), params: { removed: 1 } }
    end
    assert_equal "approved", request.reload.status

    gone = Object.new
    gone.define_singleton_method(:find_event) { |id| { "id" => id, "status" => "cancelled" } }
    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, gone) { post reopen_event_request_path(request), params: { removed: 1 } }
    end
    assert request.reload.open?
  end

  test "Reopen waits when Google can't be asked" do
    request = saved_request
    reviewer = member(reviewer: true)
    request.update!(status: "approved", decided_by: reviewer, decided_at: Time.current, published_at: Time.current, google_event_id: "hslreqy")
    down = Object.new
    down.define_singleton_method(:find_event) { |_id| raise GoogleCalendarClient::Error, "execution expired" }
    sign_in reviewer
    GoogleCalendarClient.stub(:configured?, true) do
      GoogleCalendarClient.stub(:new, down) { post reopen_event_request_path(request), params: { removed: 1 } }
    end
    assert_equal "approved", request.reload.status
    assert_includes flash[:alert], "Could not check Google Calendar"
  end

  test "no field takes a link to the calendar, and a meetup drops class answers" do
    request = saved_request(title: %(Solder <b>night</b>), cost_nonmember: %(<a href="https://phish.example">Register</a>),
                            prerequisites: %(<img src="x">None))
    entry = EventRequest::CalendarEntry.new(request)
    refute_includes entry.description, "<a"
    refute_includes entry.description, "<img"
    assert_equal "Solder night", entry.title
    refute saved_request.tap { |r| r.registration_url = %(https://x.example/"><script>) }.valid?

    meetup = saved_request(event_type: "meetup", certifies_on: "Laser cutter", prerequisites: "Laser class")
    assert_nil meetup.certifies_on
    assert_nil meetup.prerequisites
  end

  test "writing to the person who asked shows them it is being reviewed" do
    request = saved_request
    sign_in member(reviewer: true)
    post message_event_request_path(request), params: { body: "Can you do a later start?" }
    assert_equal "in_review", request.reload.status
  end

  test "from the staging run: the kind is asked for, the trap page loads, repeats read as written" do
    propose({ event_type: "" })
    assert_response :unprocessable_entity
    assert_includes response.body, "needs choosing"
    assert_equal 0, EventRequest.count

    post event_proposals_path, params: { event_request: form_fields, started: started, website: "http://spam.example" }
    assert_redirected_to event_proposal_sent_path
    follow_redirect!
    assert_response :success
    assert_includes response.body, "Thanks"

    other = saved_request(repeats: "other", repeat_notes: "First and third Friday")
    assert_equal "Repeats: First and third Friday", other.repeats_label
    refute_includes EventRequestMailer.new_request(other).subject, "say below"
    assert_equal "Repeats (how is to be agreed)", saved_request(repeats: "other", repeat_notes: "").repeats_label
  end

  test "from the staging run: a kind change lists the dropped class answers in words" do
    request = saved_request(certifies_on: "Laser cutter")
    request.assign_attributes(event_type: "meetup")
    summary = request.change_summary
    assert_includes summary, "Class or workshop -> Meetup or group"
    assert_includes summary, "Certifies on: Laser cutter -> (blank)"
  end

  test "from the staging run: an unusual repeat sent to Google asks the reviewer to set it" do
    request = saved_request(repeats: "other", repeat_notes: "First and third Friday")
    request.update!(status: "approved", decided_at: Time.current, published_at: Time.current, google_event_id: "hslreqz",
                    google_event_url: "https://calendar.google.com/x")
    sign_in member(reviewer: true)
    LabCalendar.stub(:between, []) { get event_request_path(request) }
    assert_includes response.body, "Set it in Google Calendar: First and third Friday"
  end

  test "tenth audit: the repeat warning follows the site's own send, long repeats are cut short" do
    request = saved_request(repeats: "other", repeat_notes: "First and third Friday " + ("x" * 170))
    assert_operator EventRequestMailer.new_request(request).subject.length, :<=, 180
    # Sent by the site once, reopened, then added by hand: the id stays, the warning goes.
    request.update!(status: "approved", decided_at: Time.current, published_at: Time.current, google_event_id: "hslreqz")
    sign_in member(reviewer: true)
    LabCalendar.stub(:between, []) { get event_request_path(request) }
    refute_includes response.body, "It went on as one date"
    assert_includes response.body, "First and third Friday"
  end

  test "tenth audit: a resend with a mistake still reads as a resend" do
    request = saved_request
    request.update!(status: "declined", decided_at: Time.current)
    patch event_proposal_path(request.public_token), params: { event_request: { title: "" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Send it again"
    assert_equal "declined", request.reload.status
  end

  test "staging's real event mail: the test list and staging's own requests only" do
    copied = saved_request(contact_email: "real@example.com")
    copied.update_columns(contact_email: "real@example.com")
    EventRequestMailer.note_copied_requests
    mine = saved_request
    mine.update_columns(contact_email: "me@example.com")
    mine.reload
    copied.reload
    test_list = "events-test@heatsynclabs.org"
    login = { "EVENT_MAIL_SMTP_USER" => "sender@heatsynclabs.org", "EVENT_MAIL_SMTP_PASSWORD" => "x" }
    with_env(login) do
      assert EventRequestMailer.real_for?(["Events-Test@heatsynclabs.org"], list: test_list)
      assert EventRequestMailer.real_for?(["me@example.com"], list: test_list, request: mine), "made on staging"
      refute EventRequestMailer.real_for?(["real@example.com"], list: test_list, request: copied), "copied from production"
      refute EventRequestMailer.real_for?(["events@heatsynclabs.org"], list: "events@heatsynclabs.org"), "never the real events@"
      refute EventRequestMailer.real_for?(["backup@example.com", test_list], list: test_list), "the backup stays on the box"
      refute EventRequestMailer.real_for?([], list: test_list)

      Setting.event_requests_to = test_list
      assert_kind_of Mail::SMTP, EventRequestMailer.received(mine).message.delivery_method
      assert_kind_of Mail::SMTP, EventRequestMailer.new_request(copied).message.delivery_method
      refute_kind_of Mail::SMTP, EventRequestMailer.received(copied).message.delivery_method
      Setting.event_requests_to = "events@heatsynclabs.org"
      refute_kind_of Mail::SMTP, EventRequestMailer.new_request(mine).message.delivery_method
    end
    # No login (production, and staging until one is set): never.
    with_env("EVENT_MAIL_SMTP_USER" => nil, "EVENT_MAIL_SMTP_PASSWORD" => nil) do
      refute EventRequestMailer.real_for?([test_list], list: test_list)
      refute_kind_of Mail::SMTP, EventRequestMailer.received(mine).message.delivery_method
    end
  ensure
    EventRequestMailer.instance_variable_set(:@copied_up_to, nil)
  end

  def with_env(values)
    before = values.keys.to_h { |key| [key, ENV[key]] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    before.each { |key, value| ENV[key] = value }
  end

  test "eleventh audit: a decline tells the host they can send it again; history words for an unusual repeat" do
    request = saved_request
    request.update!(status: "declined", decided_at: Time.current)
    activity = request.log!("declined", member(reviewer: true), "Needs a later start.")
    assert_includes EventRequestMailer.to_host(request, activity).body.to_s, "change it and send it again"
    request.assign_attributes(repeats: "other", repeat_notes: "First Friday")
    assert_includes request.change_summary, "Just once -> Something else"
    refute_includes request.change_summary, "say below"
  end
end
