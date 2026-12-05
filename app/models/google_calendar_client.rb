# Writes events to one Google Calendar as a Google service account: a robot
# account with its own key, given "Make changes and see event details" on that one
# calendar and nothing else. Used to put approved event requests on the
# calendar (EventRequest::CalendarEntry).
#
# Settings (both needed, or the site falls back to an "add to Google
# Calendar" link the reviewer clicks):
#   GOOGLE_CALENDAR_ID            the calendar to write to
#   GOOGLE_SERVICE_ACCOUNT_JSON   the service account's JSON key, as is
#
# Only the calendar scope is asked for.
class GoogleCalendarClient
  Error = GoogleServiceAccount::Error

  SCOPE = "https://www.googleapis.com/auth/calendar.events".freeze
  API = "https://www.googleapis.com/calendar/v3".freeze

  def self.configured?
    ENV["GOOGLE_CALENDAR_ID"].present? && ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].present?
  end

  def self.calendar_id = ENV["GOOGLE_CALENDAR_ID"].to_s

  def initialize(calendar_id: self.class.calendar_id, key_json: ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].to_s)
    @calendar_id = calendar_id
    @google = GoogleServiceAccount.new(key_json, scope: SCOPE)
  end

  # Creates the event; returns Google's copy (with "id" and "htmlLink"). If an
  # event with the same id is already there (a retry after a timeout that
  # did go through, or one taken off the calendar and approved again), it is
  # overwritten with this body and put back, so it always matches the request.
  def insert_event(body)
    response = @google.request(:post, events_url, body)
    return @google.parse(response) if response.is_a?(Net::HTTPSuccess)
    return update_event(body[:id], body) if response.code == "409" && body[:id]
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}"
  end

  # The event with this id, or nil if Google has none.
  def find_event(id)
    response = @google.request(:get, "#{events_url}/#{escape(id)}")
    return nil if response.code == "404"
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    @google.parse(response)
  end

  def update_event(id, body)
    response = @google.request(:put, "#{events_url}/#{escape(id)}", body.merge(status: "confirmed"))
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    @google.parse(response)
  end

  # For `rails event_requests:check_google`: Google's list of events says
  # what the key may do on the calendar (accessRole); writer or owner can
  # add events. Changes nothing.
  def check
    response = @google.request(:get, "#{events_url}?maxResults=1")
    if response.code == "404"
      raise Error, "#{@google.email} can't see #{@calendar_id}: check GOOGLE_CALENDAR_ID, and that the calendar is shared with this address"
    end
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    role = @google.parse(response)["accessRole"].to_s
    # writerWithoutPrivateAccess: shared with "Make changes (see private
    # events as free/busy)", which can add events too.
    unless %w[writer writerWithoutPrivateAccess owner].include?(role)
      raise Error, "#{@google.email} has #{role.presence || 'no'} access to #{@calendar_id}; share it with \"Make changes and see event details\""
    end
    "#{@google.email} can make changes to #{@calendar_id}"
  end

  private

  def events_url = "#{API}/calendars/#{escape(@calendar_id)}/events"

  def escape(value) = ERB::Util.url_encode(value)
end
