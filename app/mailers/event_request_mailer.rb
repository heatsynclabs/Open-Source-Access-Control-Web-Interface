# Mail about event requests (docs/event-requests.md). Plain text, so it reads
# the same in every mail client and through the events@ Google Group.
#
# To events@ (Setting.event_requests_to): each new request, each reply from
# the person who asked, and the daily list. Replies to those go to the person
# who asked. To the person who asked: the receipt with their status link, and
# anything a reviewer sends them. Replies to those go to events@.
class EventRequestMailer < ActionMailer::Base
  default from: "HeatSync Labs events <no-reply@heatsynclabs.org>"

  # Real mail from staging, for these emails only; staging's other mail stays
  # on the box (Mailpit). It is on when a login is set (EVENT_MAIL_SMTP_USER
  # and _PASSWORD, passed only by docker-compose.staging.yml; production's
  # file has neither, so its mail is unchanged). Staging's database is a copy
  # of production's, so it only goes out when every address is one of:
  # - the events list, unless that is the real events@ (staging's points at
  #   the test group);
  # - the person who asked, for a request made on staging itself, never for
  #   one copied from production (copied_up_to, see config/initializers).
  # Anything else, such as the events backup, stays in Mailpit.
  REAL_EVENTS_LIST = "events@heatsynclabs.org".freeze

  after_action :send_for_real_if_allowed

  def self.real_login? = ENV["EVENT_MAIL_SMTP_USER"].present? && ENV["EVENT_MAIL_SMTP_PASSWORD"].present?

  # The newest request id when the site started: those were all copied from
  # production. If it could not be read, every request counts as copied.
  def self.note_copied_requests
    @copied_up_to = EventRequest.maximum(:id) || 0
  rescue StandardError => e
    Rails.logger.error("event mail: could not read the copied requests (#{e.class}); people who asked get no real mail")
    @copied_up_to = Float::INFINITY
  end

  def self.copied?(request) = request.id <= (@copied_up_to || Float::INFINITY)

  def self.real_smtp
    {
      address: ENV["EVENT_MAIL_SMTP_ADDRESS"].presence || "smtp.gmail.com",
      port: (ENV["EVENT_MAIL_SMTP_PORT"].presence || 587).to_i,
      domain: "heatsynclabs.org",
      user_name: ENV["EVENT_MAIL_SMTP_USER"],
      password: ENV["EVENT_MAIL_SMTP_PASSWORD"],
      authentication: :plain,
      enable_starttls_auto: true,
    }
  end

  # addresses: everyone the email goes to. list: the events list. request:
  # the request it is about, if one.
  def self.real_for?(addresses, list:, request: nil)
    allowed = []
    allowed << list.downcase unless list.casecmp?(REAL_EVENTS_LIST)
    allowed << request.contact_email.downcase if request && !copied?(request)
    addresses = Array(addresses).map { |address| address.to_s.downcase }
    real_login? && addresses.any? && addresses.all? { |address| allowed.include?(address) }
  end

  def new_request(request)
    @event_request = request
    mail(to: events_list, reply_to: request.contact_email,
         # Cut short: a repeat in the person's own words can be long.
         subject: "Event request #{request.reference}: #{request.title}, #{when_text(request)}".truncate(180))
  end

  def received(request)
    @event_request = request
    mail(to: request.contact_email, reply_to: events_list,
         subject: "We got your event request (#{request.reference})")
  end

  # A reviewer's message, approval or "not this time", to the person who asked.
  def to_host(request, activity)
    @event_request = request
    @activity = activity
    subject = case activity.kind
              when "approved" then "Your event is approved: #{request.title}"
              when "published" then "Your event is on the calendar: #{request.title}"
              when "declined" then "About your event request: #{request.title}"
              else "About your event request #{request.reference}"
              end
    mail(to: request.contact_email, reply_to: events_list, subject: subject)
  end

  # What the person who asked did on their status page: replied, changed
  # the request, or withdrew it.
  # note: a line the person added to a change (it is in the history too).
  def host_reply(request, activity, note = nil)
    @event_request = request
    @activity = activity
    @note = note
    verb = { "withdrawn" => "withdrew", "edited" => "changed", "resubmitted" => "sent again" }.fetch(activity.kind, "replied about")
    mail(to: events_list, reply_to: request.contact_email,
         subject: "#{request.contact_name} #{verb} #{request.reference}: #{request.title}")
  end

  # heard: the replies, changes and withdrawals of the last day
  # (EventRequestActivity).
  def daily(open_requests, awaiting_calendar, heard = [])
    @open = open_requests
    @awaiting = awaiting_calendar
    @heard = heard
    @overdue = open_requests.select(&:overdue?)
    count = @open.size + @awaiting.size
    subject = if count.zero?
                "Event requests: #{@heard.size} #{'message'.pluralize(@heard.size)} from the people who asked"
              else
                "Event requests: #{count} waiting#{", #{@overdue.size} over 3 days" if @overdue.any?}"
              end
    mail(to: events_list, subject: subject)
  end

  def escalation(requests, to)
    @requests = requests
    mail(to: to, cc: events_list,
         subject: "Event requests open over 3 days: #{requests.size} need someone")
  end

  helper_method def when_text(request)
    text = request.starts_at ? request.starts_at.strftime("%a %b %-d, %-l:%M %P") : request.starts_on.to_s
    request.repeating? ? "#{text} (#{request.repeats_phrase})" : text
  end

  private

  # The log says which way each one went, so a tester can see why an email
  # is in Mailpit (without writing down an address that stayed there).
  def send_for_real_if_allowed
    return unless self.class.real_login?
    if self.class.real_for?(message.destinations, list: events_list.to_s.strip, request: @event_request)
      message.delivery_method(Mail::SMTP, self.class.real_smtp)
      Rails.logger.info("event mail #{action_name}: sent for real to #{message.destinations.join(', ')}")
    else
      Rails.logger.info("event mail #{action_name}: kept in the staging mailbox (the real events@, the backup, or someone from production's data)")
    end
  end

  def events_list = Setting.event_requests_to.presence || "events@heatsynclabs.org"
end
