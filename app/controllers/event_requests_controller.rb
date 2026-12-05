# The review queue for event requests (docs/event-requests.md), for event
# reviewers (the "Event reviewer" role on a member's profile) and admins.
#
# Anyone in the queue can take a request, which puts their name on it so two
# people do not answer the same one. Every action is written to the request's
# history, and decisions also go to the audit log.
class EventRequestsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_reviewer
  before_action :load_request, except: :index
  before_action :require_open, only: [:approve, :decline, :take, :release]

  TABS = {
    "open" => "Waiting",
    "calendar" => "Approved, not on the calendar",
    "approved" => "Approved",
    "closed" => "Declined and withdrawn",
    "all" => "All",
  }.freeze

  def index
    @tab = TABS.key?(params[:tab]) ? params[:tab] : "open"
    scope = EventRequest.includes(:reviewer)
    @requests = case @tab
                when "open" then scope.open_requests.oldest_first
                when "calendar" then scope.awaiting_calendar.order(:starts_on)
                when "approved" then scope.where(status: "approved").order(starts_on: :desc)
                when "closed" then scope.where(status: %w[declined withdrawn]).order(decided_at: :desc)
                else scope.order(created_at: :desc)
                end
    @requests = @requests.limit(200)
    @counts = {
      "open" => EventRequest.open_requests.count,
      "calendar" => EventRequest.awaiting_calendar.count,
      "overdue" => EventRequest.overdue.count,
    }
  end

  def show
    @calendar_events = @event_request.same_day_events
    @same_day = @event_request.same_day_requests
    @entry = EventRequest::CalendarEntry.new(@event_request)
    @google = GoogleCalendarClient.configured?
  end

  def edit
  end

  # A reviewer tidies the details before approving (title, time, text).
  def update
    @event_request.assign_attributes(params.require(:event_request).permit(*EventProposalsController::FIELDS))
    changes = @event_request.change_summary
    if changes.blank?
      redirect_to event_request_path(@event_request), notice: "Nothing changed."
    elsif @event_request.save
      @event_request.log!("changed", current_user, changes)
      redirect_to event_request_path(@event_request), notice: "Saved."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def take
    if @event_request.reviewer && @event_request.reviewer != current_user && params[:confirm].blank?
      return redirect_to(event_request_path(@event_request), alert: ERB::Util.html_escape("#{@event_request.reviewer.name} has this one. Use Take it over if they asked you to."))
    end
    # Locked and read again, so a withdrawal a moment ago is not overwritten.
    @event_request.with_lock do
      @event_request.update!(reviewer: current_user, taken_at: Time.current, status: @event_request.open? ? "in_review" : @event_request.status)
    end
    @event_request.log!("taken", current_user)
    redirect_to event_request_path(@event_request), notice: "It is yours. The others see your name on it."
  end

  def release
    @event_request.with_lock do
      @event_request.update!(reviewer: nil, taken_at: nil, status: @event_request.status == "in_review" ? "submitted" : @event_request.status)
    end
    @event_request.log!("released", current_user)
    redirect_to event_request_path(@event_request), notice: "Back in the queue for anyone to take."
  end

  def checklist
    ticked = Array(params[:items]) & @event_request.checklist_items.keys
    list = @event_request.checklist_items.keys.to_h do |key|
      previous = @event_request.checklist[key]
      if ticked.include?(key)
        [key, previous.presence || { "by" => current_user.name, "at" => Time.current.iso8601 }]
      else
        [key, nil]
      end
    end.compact
    if list != @event_request.checklist
      @event_request.update!(checklist: list)
      @event_request.log!("checklist", current_user, "#{list.size} of #{@event_request.checklist_items.size} ticked")
    end
    redirect_to event_request_path(@event_request, anchor: "checklist"), notice: "Checklist saved."
  end

  # A note for the other reviewers; the person who asked never sees it.
  def note
    body = params[:body].to_s.strip[0, 5000]
    return redirect_to(event_request_path(@event_request), alert: "Write the note first.") if body.blank?
    @event_request.log!("note", current_user, body)
    redirect_to event_request_path(@event_request, anchor: "history"), notice: "Note saved."
  end

  # A message to the person who asked, by email and on their status page.
  def message
    body = params[:body].to_s.strip[0, 5000]
    return redirect_to(event_request_path(@event_request), alert: "Write the message first.") if body.blank?
    claim_if_unclaimed
    activity = @event_request.log!("message", current_user, body)
    notice = send_to_host(activity) ? "Sent to #{@event_request.contact_name}." : "Saved. #{MAIL_FAILED}"
    redirect_to event_request_path(@event_request, anchor: "history"), notice: ERB::Util.html_escape(notice)
  end

  def approve
    claim_if_unclaimed
    return already_decided unless decide!("approved")
    activity = @event_request.log!("approved", current_user, params[:body].to_s.strip[0, 5000])
    audit_event("event_request.approve", @event_request, "#{@event_request.reference} #{@event_request.title}")
    notice = "Approved."
    if GoogleCalendarClient.configured?
      notice += publish_to_google ? " It is on the calendar." : " It did not go on the calendar: #{@publish_error}. Use Add to Google Calendar below."
    else
      notice += " Now put it on the calendar with the button below, then press Mark as on the calendar."
    end
    notice += " #{MAIL_FAILED}" unless send_to_host(activity)
    redirect_to event_request_path(@event_request), notice: ERB::Util.html_escape(notice)
  end

  def decline
    body = params[:body].to_s.strip[0, 5000]
    return redirect_to(event_request_path(@event_request, anchor: "decide"), alert: "Say why, in a line or two. It goes to the person who asked.") if body.blank?
    claim_if_unclaimed
    return already_decided unless decide!("declined")
    activity = @event_request.log!("declined", current_user, body)
    audit_event("event_request.decline", @event_request, "#{@event_request.reference} #{@event_request.title}")
    sent = send_to_host(activity)
    redirect_to event_request_path(@event_request), notice: sent ? "Declined, and the person who asked has your note." : "Declined. #{MAIL_FAILED}"
  end

  # Approved requests only: send it to Google now (after a failed try), or
  # record that someone added it by hand.
  def publish
    return redirect_to(event_request_path(@event_request), alert: "Approve it first.") unless @event_request.approved?
    return redirect_to(event_request_path(@event_request), notice: "It is already on the calendar.") if @event_request.on_calendar?

    if params[:by_hand].present?
      marked = EventRequest.where(id: @event_request.id, published_at: nil)
                           .update_all(published_at: Time.current, published_by_id: current_user.id, updated_at: Time.current)
      return redirect_to(event_request_path(@event_request), notice: "It is already on the calendar.") if marked.zero?
      @event_request.reload
      activity = @event_request.log!("published", current_user)
    elsif GoogleCalendarClient.configured? && publish_to_google
      return redirect_to(event_request_path(@event_request), notice: "It is already on the calendar.") unless @published_now
      activity = @event_request.activities.where(kind: "published").last
    else
      return redirect_to(event_request_path(@event_request), alert: ERB::Util.html_escape("It did not go on the calendar: #{@publish_error || 'no Google key is set'}."))
    end
    notice = send_to_host(activity) ? "On the calendar. The person who asked has been told." : "On the calendar. #{MAIL_FAILED}"
    redirect_to event_request_path(@event_request), notice: notice
  end

  # Undo a decision (a slip of the finger, or the host fixed it). Once it is
  # on the calendar, only after someone took it off there by hand
  # (params[:removed]); this page can't remove it from Google.
  def reopen
    return redirect_to(event_request_path(@event_request)) if @event_request.open?
    found_on_google if @event_request.approved? && !@event_request.on_calendar?
    was_on_calendar = @event_request.on_calendar?
    if was_on_calendar && params[:removed].present? && (problem = google_lookup_problem)
      return redirect_to(event_request_path(@event_request), alert: ERB::Util.html_escape("Could not check Google Calendar just now (#{problem}). Try again in a minute."))
    end
    if was_on_calendar && (params[:removed].blank? || still_on_google?)
      return redirect_to(event_request_path(@event_request), alert: "It is on the calendar. Remove it in Google Calendar first, then reopen it here.")
    end
    @event_request.update!(status: @event_request.reviewer ? "in_review" : "submitted", decided_by: nil, decided_at: nil,
                           published_at: nil, published_by: nil, google_event_url: nil)
    @event_request.log!("reopened", current_user, ("Taken off the calendar." if was_on_calendar))
    audit_event("event_request.reopen", @event_request, "#{@event_request.reference} #{@event_request.title}")
    redirect_to event_request_path(@event_request), notice: "Open again."
  end

  MAIL_FAILED = "The email to the person who asked did not go; it is on their status page, and you can write to them again.".freeze

  private

  # Moves an open request to its decision in one step, so two clicks (or two
  # reviewers) can't both decide it and send two emails.
  def decide!(status)
    now = Time.current
    won = EventRequest.where(id: @event_request.id, status: EventRequest::OPEN)
                      .update_all(status: status, decided_by_id: current_user.id, decided_at: now, updated_at: now)
    @event_request.reload
    won == 1
  end

  def already_decided
    redirect_to event_request_path(@event_request), alert: "Someone decided it a moment ago: #{@event_request.status_label.downcase}."
  end

  # Sent now rather than later, so a mail problem shows up on the page
  # instead of vanishing. The message is in the history either way.
  def send_to_host(activity)
    EventRequestMailer.to_host(@event_request, activity).deliver_now
    true
  rescue StandardError => e
    Rails.logger.error("event request #{@event_request.reference}: mail to host failed: #{e.class}: #{e.message}")
    @event_request.log!("note", "Members site", "The email to #{@event_request.contact_name} about this did not go.")
    false
  end

  # A Google try can time out after the event was made. Before an approved
  # request is reopened, look for it under its fixed id, and if it is there,
  # record it, so Reopen asks for it to be taken off first.
  def found_on_google
    return unless GoogleCalendarClient.configured?
    event = GoogleCalendarClient.new.find_event(EventRequest::CalendarEntry.new(@event_request).google_id)
    return unless event && event["status"] != "cancelled"
    @event_request.update!(google_event_id: event["id"], google_event_url: event["htmlLink"], published_at: Time.current)
    @event_request.log!("note", "Members site", "Found it on the Google calendar after all.")
  rescue StandardError => e
    Rails.logger.error("event request #{@event_request.reference}: Google lookup failed: #{e.class}: #{e.message}")
  end

  # With a Google key, check the event really is gone before believing it.
  # If Google can't be asked (a timeout, an error), Reopen waits: going ahead
  # could leave a declined event on the public calendar.
  def still_on_google?
    return false unless GoogleCalendarClient.configured? && @event_request.google_event_id
    @google_event = GoogleCalendarClient.new.find_event(@event_request.google_event_id) unless defined?(@google_event)
    @google_event.present? && @google_event["status"] != "cancelled"
  end

  # Why Google could not be asked, or nil when it answered.
  def google_lookup_problem
    still_on_google?
    nil
  rescue StandardError => e
    Rails.logger.error("event request #{@event_request.reference}: Google lookup failed: #{e.class}: #{e.message}")
    e.message.truncate(150)
  end

  def require_reviewer
    authorize! :review, EventRequest
  end

  def load_request
    @event_request = EventRequest.find(params[:id])
  end

  def require_open
    return if @event_request.open?
    redirect_to event_request_path(@event_request), alert: "It is #{@event_request.status_label.downcase} already. Reopen it first to change the decision."
  end

  # Locked and read again first: a withdrawal a moment ago stays withdrawn,
  # and decide! then finds it closed.
  def claim_if_unclaimed
    @event_request.with_lock do
      next if @event_request.reviewer
      # Someone is on it now, so the person who asked sees "Being reviewed".
      @event_request.update!(reviewer: current_user, taken_at: Time.current,
                             status: @event_request.status == "submitted" ? "in_review" : @event_request.status)
    end
  end

  def publish_to_google
    entry = EventRequest::CalendarEntry.new(@event_request)
    event = GoogleCalendarClient.new.insert_event(entry.google_body)
    now = Time.current
    # One step: if another click got here first, it already told the host.
    @published_now = EventRequest.where(id: @event_request.id, published_at: nil)
                                 .update_all(google_event_id: event["id"], google_event_url: event["htmlLink"], published_at: now,
                                             published_by_id: current_user.id, updated_at: now) == 1
    @event_request.reload
    @event_request.log!("published", current_user) if @published_now
    true
  rescue StandardError => e
    # Any failure (Google's answer, the network, an odd reply) leaves the
    # request approved with the by-hand button; the fixed event id makes a
    # retry safe.
    Rails.logger.error("event request #{@event_request.reference}: publish failed: #{e.class}: #{e.message}")
    @publish_error = e.is_a?(GoogleCalendarClient::Error) ? e.message : "an unexpected answer (#{e.class})"
    @event_request.log!("note", "Members site", "Could not put it on the Google calendar: #{@publish_error}")
    false
  end
end
