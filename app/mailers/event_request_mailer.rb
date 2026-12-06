# Mail about event requests (docs/event-requests.md). Plain text, so it reads
# the same in every mail client and through the events@ Google Group.
#
# To events@ (Setting.event_requests_to): each new request, each reply from
# the person who asked, and the daily list. Replies to those go to the person
# who asked. To the person who asked: the receipt with their status link, and
# anything a reviewer sends them. Replies to those go to events@.
class EventRequestMailer < ActionMailer::Base
  default from: "HeatSync Labs events <no-reply@heatsynclabs.org>"

  # Real mail from a test copy (staging), for these emails only. Staging's
  # usual mail stays on the box (Mailpit). With EVENT_MAIL_REAL_TO set, an
  # email whose every address (to, cc, bcc) is on that list goes out for real
  # through its own login (EVENT_MAIL_SMTP_*, passed in docker-compose.staging.yml). Any other address, such as the
  # real events@ or a real host copied in with production's data, keeps it
  # on the box. Production sets neither, and its mail is unchanged.
  REAL_TO = ENV.fetch("EVENT_MAIL_REAL_TO", "").split(/[\s,]+/).map(&:downcase).reject(&:empty?).freeze

  after_action :send_for_real_if_allowed

  def self.real_to = REAL_TO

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

  # Every address is on the list, and a login is set.
  def self.real_for?(addresses, allowed = real_to)
    addresses = Array(addresses).map { |address| address.to_s.downcase }
    allowed.any? && ENV["EVENT_MAIL_SMTP_USER"].present? && ENV["EVENT_MAIL_SMTP_PASSWORD"].present? &&
      addresses.any? && addresses.all? { |address| allowed.include?(address) }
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
  # is in Mailpit (without writing an address that is not on the list).
  def send_for_real_if_allowed
    return if self.class.real_to.empty?
    if self.class.real_for?(message.destinations)
      message.delivery_method(Mail::SMTP, self.class.real_smtp)
      Rails.logger.info("event mail #{action_name}: sent for real to #{message.destinations.join(', ')}")
    else
      Rails.logger.info("event mail #{action_name}: kept in the staging mailbox (an address is not on EVENT_MAIL_REAL_TO, or no login is set)")
    end
  end

  def events_list = Setting.event_requests_to.presence || "events@heatsynclabs.org"
end
