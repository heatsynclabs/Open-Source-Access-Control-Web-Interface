class EventRequest
  # An approved request as a calendar event: the Google Calendar API body,
  # and the "add to Google Calendar" link a reviewer uses when the site has no
  # Google key. The description is written the way heatsynclabs.org reads
  # events (LabCalendar::Event): a "$" price and a sign-up link in the text.
  #
  # The contact's name, email and phone never go on the public calendar.
  class CalendarEntry
    ZONE = "America/Phoenix".freeze
    DAYS = %w[SU MO TU WE TH FR SA].freeze

    def initialize(request)
      @request = request
    end

    def title = @request.title

    def description
      lines = []
      lines << cost_line
      lines << "Sign up: #{@request.registration_url}" if @request.registration_url
      lines << "Certifies on: #{@request.certifies_on}" if @request.certifies_on
      lines << "Prerequisite: #{@request.prerequisites}" if @request.prerequisites
      lines << "Minimum age: #{@request.minimum_age}" if @request.minimum_age.present? && @request.minimum_age != "None"
      lines << "Up to #{@request.max_participants} people" if @request.max_participants
      [@request.description.to_s.strip, lines.compact.join("\n")].reject(&:blank?).join("\n\n")
    end

    def cost_line
      @request.paid? ? "Cost: #{@request.cost_text}" : "Free"
    end

    # Google's repeat rule, or nil for one date or a repeat to set by hand.
    def rrule
      base = case @request.repeats
             when "weekly" then "FREQ=WEEKLY"
             when "every_2_weeks" then "FREQ=WEEKLY;INTERVAL=2"
             when "monthly" then "FREQ=MONTHLY;BYDAY=#{nth_weekday}"
             end
      return nil unless base
      @request.repeat_until ? "#{base};UNTIL=#{until_utc}" : base
    end

    # The body for events.insert. The id is fixed per request, so sending it
    # twice can never make two events (Google answers 409 the second time).
    def google_body
      body = {
        id: google_id,
        summary: title,
        description: description,
        location: EventRequest::LOCATION,
        start: { dateTime: @request.starts_at.iso8601, timeZone: ZONE },
        end: { dateTime: @request.ends_at.iso8601, timeZone: ZONE },
        extendedProperties: { private: { hsl_request: @request.reference } },
      }
      body[:recurrence] = ["RRULE:#{rrule}"] if rrule
      body
    end

    # Google event ids allow 0-9 and a-v only. The creation time is in it so
    # a staging database restored over again never reuses an id.
    def google_id
      "hslreq#{@request.id.to_s(32)}t#{@request.created_at.to_i.to_s(32)}"
    end

    # Google Calendar's own "add event" page, filled in. The reviewer picks
    # the lab calendar there and saves.
    def add_link
      params = {
        action: "TEMPLATE",
        text: title,
        dates: "#{local_stamp(@request.starts_at)}/#{local_stamp(@request.ends_at)}",
        ctz: ZONE,
        details: description,
        location: EventRequest::LOCATION,
      }
      params[:recur] = "RRULE:#{rrule}" if rrule
      "https://calendar.google.com/calendar/render?#{params.to_query}"
    end

    private

    def nth_weekday
      day = @request.starts_on
      nth = ((day.day - 1) / 7) + 1
      nth = -1 if nth == 5
      "#{nth}#{DAYS[day.wday]}"
    end

    def until_utc
      Time.find_zone(ZONE).local(@request.repeat_until.year, @request.repeat_until.month, @request.repeat_until.day)
          .end_of_day.utc.strftime("%Y%m%dT%H%M%SZ")
    end

    def local_stamp(time)
      time.in_time_zone(ZONE).strftime("%Y%m%dT%H%M%S")
    end
  end
end
