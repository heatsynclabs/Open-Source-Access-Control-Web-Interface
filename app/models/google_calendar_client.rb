require "net/http"
require "openssl"
require "base64"

# Writes events to one Google Calendar as a Google service account: a robot
# account with its own key, given "Make changes to events" on that one
# calendar and nothing else. Used to put approved event requests on the
# calendar (EventRequest::CalendarEntry).
#
# Settings (both needed, or the site falls back to an "add to Google
# Calendar" link the reviewer clicks):
#   GOOGLE_CALENDAR_ID            the calendar to write to
#   GOOGLE_SERVICE_ACCOUNT_JSON   the service account's JSON key, as is
#
# Only the calendar scope is asked for. The token lasts an hour and is kept
# in memory for 50 minutes.
class GoogleCalendarClient
  class Error < StandardError; end

  SCOPE = "https://www.googleapis.com/auth/calendar.events".freeze
  API = "https://www.googleapis.com/calendar/v3".freeze
  TIMEOUT = 10

  def self.configured?
    ENV["GOOGLE_CALENDAR_ID"].present? && ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].present?
  end

  def self.calendar_id = ENV["GOOGLE_CALENDAR_ID"].to_s

  def initialize(calendar_id: self.class.calendar_id, key_json: ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].to_s)
    @calendar_id = calendar_id
    @key = JSON.parse(key_json)
  rescue JSON::ParserError
    raise Error, "GOOGLE_SERVICE_ACCOUNT_JSON is not a JSON key"
  end

  # Creates the event; returns Google's copy (with "id" and "htmlLink"). If an
  # event with the same id is already there (a retry after a timeout that
  # did go through, or one taken off the calendar and approved again), it is
  # overwritten with this body and put back, so it always matches the request.
  def insert_event(body)
    response = request(:post, events_path, body)
    return parse(response) if response.is_a?(Net::HTTPSuccess)
    return update_event(body[:id], body) if response.code == "409" && body[:id]
    raise Error, "Google answered #{response.code}: #{error_text(response)}"
  end

  # The event with this id, or nil if Google has none.
  def find_event(id)
    response = request(:get, "#{events_path}/#{escape(id)}")
    return nil if response.code == "404"
    raise Error, "Google answered #{response.code}: #{error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    parse(response)
  end

  def update_event(id, body)
    response = request(:put, "#{events_path}/#{escape(id)}", body.merge(status: "confirmed"))
    raise Error, "Google answered #{response.code}: #{error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    parse(response)
  end

  private

  def events_path = "/calendars/#{escape(@calendar_id)}/events"

  def request(verb, path, body = nil)
    uri = URI("#{API}#{path}")
    req = { post: Net::HTTP::Post, put: Net::HTTP::Put, get: Net::HTTP::Get }.fetch(verb).new(uri)
    req["Authorization"] = "Bearer #{access_token}"
    if body
      req["Content-Type"] = "application/json"
      req.body = body.to_json
    end
    http(uri) { |h| h.request(req) }
  end

  def access_token
    cached = self.class.token_cache[@key["client_email"]]
    return cached[:token] if cached && cached[:until] > Time.current

    uri = URI(@key.fetch("token_uri", "https://oauth2.googleapis.com/token"))
    response = http(uri) do |h|
      h.request(Net::HTTP::Post.new(uri).tap do |req|
        req.set_form_data("grant_type" => "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion" => assertion(uri.to_s))
      end)
    end
    raise Error, "Google refused the service account key (#{response.code}): #{error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    token = parse(response)["access_token"]
    raise Error, "Google sent no access token" if token.blank?
    self.class.token_cache[@key["client_email"]] = { token: token, until: 50.minutes.from_now }
    token
  end

  # A JWT signed with the service account's private key (RS256).
  def assertion(audience)
    now = Time.current.to_i
    header = { alg: "RS256", typ: "JWT" }
    claims = { iss: @key.fetch("client_email"), scope: SCOPE, aud: audience, iat: now, exp: now + 3600 }
    unsigned = [header, claims].map { |part| Base64.urlsafe_encode64(part.to_json, padding: false) }.join(".")
    key = OpenSSL::PKey::RSA.new(@key.fetch("private_key"))
    "#{unsigned}.#{Base64.urlsafe_encode64(key.sign(OpenSSL::Digest::SHA256.new, unsigned), padding: false)}"
  rescue KeyError, OpenSSL::PKey::PKeyError => e
    raise Error, "the service account key is incomplete (#{e.class})"
  end

  def http(uri, &block)
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: TIMEOUT, read_timeout: TIMEOUT,
                    write_timeout: TIMEOUT, &block)
  rescue Timeout::Error, IOError, SocketError, SystemCallError, OpenSSL::SSL::SSLError,
         Net::HTTPBadResponse, Net::ProtocolError => e
    raise Error, "could not reach Google (#{e.class})"
  end

  def parse(response)
    data = JSON.parse(response.body)
    raise Error, "Google sent an answer this site can't read" unless data.is_a?(Hash)
    data
  rescue JSON::ParserError
    raise Error, "Google sent an answer this site can't read"
  end

  # Google's error in words. The Calendar API sends {"error": {"message": ..}};
  # the token endpoint sends {"error": "invalid_grant", "error_description": ..}.
  def error_text(response)
    data = JSON.parse(response.body)
    data = {} unless data.is_a?(Hash)
    error = data["error"]
    text = error.is_a?(Hash) ? error["message"] : [error, data["error_description"]].compact.join(": ")
    text.presence || response.body.to_s[0, 200]
  rescue JSON::ParserError
    response.body.to_s[0, 200]
  end

  def escape(value) = ERB::Util.url_encode(value)

  def self.token_cache = (@token_cache ||= {})
end
