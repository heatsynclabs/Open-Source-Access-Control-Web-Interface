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
  before_action :require_open, only: [:approve, :decline]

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
    @event_request.update!(reviewer: current_user, taken_at: Time.current, status: @event_request.open? ? "in_review" : @event_request.status)
    @event_request.log!("taken", current_user)
    redirect_to event_request_path(@event_request), notice: "It is yours. The others see your name on it."
  end

  def release
    @event_request.update!(reviewer: nil, taken_at: nil, status: @event_request.status == "in_review" ? "submitted" : @event_request.status)
    @event_request.log!("released", current_user)
    redirect_to event_request_path(@event_request), notice: "Back in the queue for anyone to take."
  end

  def checklist
    ticked = Array(params[:items]) & EventRequest::CHECKLIST.keys
    list = EventRequest::CHECKLIST.keys.to_h do |key|
      previous = @event_request.checklist[key]
      if ticked.include?(key)
        [key, previous.presence || { "by" => current_user.name, "at" => Time.current.iso8601 }]
      else
        [key, nil]
      end
    end.compact
    if list != @event_request.checklist
      @event_request.update!(checklist: list)
      @event_request.log!("checklist", current_user, "#{list.size} of #{EventRequest::CHECKLIST.size} ticked")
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
    EventRequestMailer.to_host(@event_request, activity).deliver_later
    redirect_to event_request_path(@event_request, anchor: "history"), notice: "Sent to #{ERB::Util.html_escape(@event_request.contact_name)}."
  end

  def approve
    claim_if_unclaimed
    @event_request.update!(status: "approved", decided_by: current_user, decided_at: Time.current)
    activity = @event_request.log!("approved", current_user, params[:body].to_s.strip[0, 5000])
    audit_event("event_request.approve", @event_request, "#{@event_request.reference} #{@event_request.title}")
    notice = "Approved."
    if GoogleCalendarClient.configured?
      notice += publish_to_google ? " It is on the calendar." : " It did not go on the calendar: #{@publish_error}. Use Add to Google Calendar below."
    else
      notice += " Now put it on the calendar with the button below, then press Mark as on the calendar."
    end
    EventRequestMailer.to_host(@event_request, activity).deliver_later
    redirect_to event_request_path(@event_request), notice: ERB::Util.html_escape(notice)
  end

  def decline
    body = params[:body].to_s.strip[0, 5000]
    return redirect_to(event_request_path(@event_request, anchor: "decide"), alert: "Say why, in a line or two. It goes to the person who asked.") if body.blank?
    claim_if_unclaimed
    @event_request.update!(status: "declined", decided_by: current_user, decided_at: Time.current)
    activity = @event_request.log!("declined", current_user, body)
    audit_event("event_request.decline", @event_request, "#{@event_request.reference} #{@event_request.title}")
    EventRequestMailer.to_host(@event_request, activity).deliver_later
    redirect_to event_request_path(@event_request), notice: "Declined, and the person who asked has your note."
  end

  # Approved requests only: send it to Google now (after a failed try), or
  # record that someone added it by hand.
  def publish
    return redirect_to(event_request_path(@event_request), alert: "Approve it first.") unless @event_request.approved?
    return redirect_to(event_request_path(@event_request), notice: "It is already on the calendar.") if @event_request.on_calendar?

    if params[:by_hand].present?
      @event_request.update!(published_at: Time.current, published_by: current_user)
      activity = @event_request.log!("published", current_user, "added by hand")
    elsif GoogleCalendarClient.configured? && publish_to_google
      activity = @event_request.activities.where(kind: "published").last
    else
      return redirect_to(event_request_path(@event_request), alert: ERB::Util.html_escape("It did not go on the calendar: #{@publish_error || 'no Google key is set'}."))
    end
    EventRequestMailer.to_host(@event_request, activity).deliver_later
    redirect_to event_request_path(@event_request), notice: "On the calendar. The person who asked has been told."
  end

  # Undo a decision (a slip of the finger, or the host fixed it). Once it is
  # on the calendar, only after someone took it off there by hand
  # (params[:removed]); this page can't remove it from Google.
  def reopen
    return redirect_to(event_request_path(@event_request)) if @event_request.open?
    was_on_calendar = @event_request.on_calendar?
    if was_on_calendar && params[:removed].blank?
      return redirect_to(event_request_path(@event_request), alert: "It is on the calendar. Remove it in Google Calendar first, then reopen it here.")
    end
    @event_request.update!(status: @event_request.reviewer ? "in_review" : "submitted", decided_by: nil, decided_at: nil,
                           published_at: nil, published_by: nil, google_event_url: nil)
    @event_request.log!("reopened", current_user, ("Taken off the calendar." if was_on_calendar))
    audit_event("event_request.reopen", @event_request, "#{@event_request.reference} #{@event_request.title}")
    redirect_to event_request_path(@event_request), notice: "Open again."
  end

  private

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

  def claim_if_unclaimed
    return if @event_request.reviewer
    @event_request.update!(reviewer: current_user, taken_at: Time.current)
  end

  def publish_to_google
    entry = EventRequest::CalendarEntry.new(@event_request)
    event = GoogleCalendarClient.new.insert_event(entry.google_body)
    @event_request.update!(google_event_id: event["id"], google_event_url: event["htmlLink"],
                     published_at: Time.current, published_by: current_user)
    @event_request.log!("published", current_user)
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
