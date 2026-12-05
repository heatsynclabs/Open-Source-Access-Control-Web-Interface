# The public side of event requests: anyone, member or not, signed in or
# not, can propose an event (/events/propose). They get a status link
# (/events/requests/:token) where they can follow it, change it while it
# waits, write to the reviewers, or withdraw it. The token in the link is
# the only key; it is long and random.
#
# The request is saved first and events@ is told after (EventRequestAlertJob),
# so a mail problem never loses a request.
class EventProposalsController < ApplicationController
  FIELDS = %i[contact_name contact_email contact_phone event_type title starts_on start_time duration_hours host_needed
              cost_nonmember cost_member minimum_age max_participants description other_info needs_from_lab
              dates_flexible repeats repeat_until repeat_notes registration_url certifies_on prerequisites].freeze
  # Seconds a person takes at least to fill the form; faster is a script.
  MIN_SECONDS = 4
  # How long a loaded form stays good to send.
  FORM_LASTS = 1.day
  # Saved requests from one address in an hour. Forms sent back with a
  # mistake don't count, so someone fixing their answers is never stopped.
  PER_HOUR = 5

  before_action :load_request, except: [:new, :create]
  before_action :require_open, only: [:edit, :update, :withdraw]

  # Behind Cloudflare, remote_ip is Cloudflare's address, shared by many
  # people; Cloudflare passes the visitor's own, which is believed only on
  # requests that really came from Cloudflare (CloudflareNetwork).
  rate_limit to: 30, within: 1.hour, only: :create, by: -> { visitor_ip },
             with: -> { redirect_to new_event_proposal_path, alert: "That is a lot of requests from one place. Try again in an hour, or email events@heatsynclabs.org." }
  rate_limit to: 20, within: 1.hour, only: [:reply, :update], by: -> { params[:token] },
             with: -> { redirect_to event_proposal_path(params[:token]), alert: "That is a lot of messages. Try again later." }

  def new
    # No kind chosen yet: the person picks one.
    @event_request = EventRequest.new(repeats: "once", duration_hours: 2, event_type: nil)
    if user_signed_in?
      @event_request.contact_name = current_user.name
      @event_request.contact_email = current_user.email
      @event_request.contact_phone = current_user.phone
    end
  end

  def create
    # A field people never see: only scripts fill it in. They get the thank
    # you page, and nothing is saved.
    return redirect_to(event_proposal_sent_path) if params[:website].present?

    @event_request = EventRequest.new(proposal_params)
    @event_request.user = current_user if user_signed_in?
    @event_request.submitted_ip = visitor_ip

    if (problem = timing_problem)
      flash.now[:alert] = problem
      return render :new, status: :unprocessable_entity
    end
    if EventRequest.where(submitted_ip: visitor_ip, created_at: 1.hour.ago..).count >= PER_HOUR
      flash.now[:alert] = "That is a lot of requests from one place. Try again in an hour, or email events@heatsynclabs.org."
      return render :new, status: :too_many_requests
    end

    if @event_request.save(context: :public_form)
      @event_request.log!("submitted", @event_request.contact_name)
      EventRequestAlertJob.perform_later(@event_request.id)
      redirect_to event_proposal_path(@event_request.public_token), notice: "Sent. Your request is #{@event_request.reference}. A copy and this page's link are on their way to #{ERB::Util.html_escape(@event_request.contact_email)}."
    else
      render :new, status: :unprocessable_entity
    end
  end

  # Shown to scripts caught by the hidden field.
  def sent
  end

  def show
    @lines = @event_request.activities.public_lines
  end

  def edit
  end

  def update
    @event_request.assign_attributes(proposal_params)
    changes = @event_request.change_summary
    if changes.blank?
      redirect_to event_proposal_path(@event_request.public_token), notice: "Nothing changed."
    elsif @event_request.save(context: :public_form)
      activity = @event_request.log!("edited", @event_request.contact_name, changes)
      EventRequestMailer.host_reply(@event_request, activity).deliver_later
      redirect_to event_proposal_path(@event_request.public_token), notice: "Saved. The reviewers see the change."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def reply
    body = params[:body].to_s.strip[0, 5000]
    return redirect_to(event_proposal_path(@event_request.public_token), alert: "Write something first.") if body.blank?
    activity = @event_request.log!("reply", @event_request.contact_name, body)
    EventRequestMailer.host_reply(@event_request, activity).deliver_later
    redirect_to event_proposal_path(@event_request.public_token), notice: "Sent to the reviewers."
  end

  def withdraw
    # One step, so a reviewer's decision a moment earlier is never overwritten.
    now = Time.current
    done = EventRequest.where(id: @event_request.id, status: EventRequest::OPEN)
                       .update_all(status: "withdrawn", decided_at: now, updated_at: now)
    @event_request.reload
    return require_open if done.zero?
    activity = @event_request.log!("withdrawn", @event_request.contact_name, params[:reason].to_s.strip[0, 2000])
    EventRequestMailer.host_reply(@event_request, activity).deliver_later
    redirect_to event_proposal_path(@event_request.public_token), notice: "Withdrawn. Thanks for letting the lab know."
  end

  private

  def load_request
    @event_request = EventRequest.find_by(public_token: params[:token].to_s)
    return if @event_request && params[:token].to_s.length >= 24
    render file: Rails.public_path.join("404.html"), status: :not_found, layout: false
  end

  def require_open
    return if @event_request.open?
    redirect_to event_proposal_path(@event_request.public_token),
                alert: "This request is #{@event_request.status_label.downcase}, so it can't be changed here. Write to the reviewers below instead."
  end

  def proposal_params
    params.require(:event_request).permit(*FIELDS)
  end

  def visitor_ip = CloudflareNetwork.visitor_ip(request)

  # The form carries a signed note of when it was loaded (_form.html.erb).
  def timing_problem
    started = Rails.application.message_verifier(:event_proposal).verified(params[:started].to_s)
    return "This form was open a long time. Check it and send it again." if started.nil?
    "That was quick. Check the form and send it again." if Time.current.to_f - started.to_f < MIN_SECONDS
  end
end
