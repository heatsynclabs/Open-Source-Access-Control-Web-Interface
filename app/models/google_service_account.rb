require "net/http"
require "openssl"
require "base64"

# Signs in to Google as a service account (a robot account with its own JSON
# key) and makes the HTTP calls. Shared by GoogleCalendarClient and
# GoogleGroupClient, so each asks only for the one scope it needs. The
# service account acts as itself: it has only what it was given (editor on
# one calendar, owner of one group), never another user's access.
#
# The key (GOOGLE_SERVICE_ACCOUNT_JSON) may be the JSON file as is, or the
# same file base64 encoded, which survives env var editors that mangle
# quotes and new lines.
#
# A token lasts an hour and is kept in memory for 50 minutes.
class GoogleServiceAccount
  class Error < StandardError; end

  TIMEOUT = 10

  def self.read_key(value)
    text = value.to_s.strip
    text = Base64.decode64(text) unless text.start_with?("{")
    key = JSON.parse(text)
    raise Error, "GOOGLE_SERVICE_ACCOUNT_JSON is not a JSON key" unless key.is_a?(Hash)
    key
  rescue JSON::ParserError
    raise Error, "GOOGLE_SERVICE_ACCOUNT_JSON is not a JSON key"
  end

  def initialize(key_json, scope:)
    @key = self.class.read_key(key_json)
    @scope = scope
  end

  # The service account's own address, for checks and messages.
  def email = @key["client_email"].to_s

  # verb: :get, :post, :put or :delete. Returns the Net::HTTPResponse.
  def request(verb, url, body = nil)
    uri = URI(url)
    req = { get: Net::HTTP::Get, post: Net::HTTP::Post, put: Net::HTTP::Put, delete: Net::HTTP::Delete }.fetch(verb).new(uri)
    req["Authorization"] = "Bearer #{access_token}"
    if body
      req["Content-Type"] = "application/json"
      req.body = body.to_json
    end
    http(uri) { |h| h.request(req) }
  end

  def parse(response)
    data = JSON.parse(response.body)
    raise Error, "Google sent an answer this site can't read" unless data.is_a?(Hash)
    data
  rescue JSON::ParserError
    raise Error, "Google sent an answer this site can't read"
  end

  # Google's error in words. The APIs send {"error": {"message": ..}}; the
  # token endpoint sends {"error": "invalid_grant", "error_description": ..}.
  def error_text(response)
    data = JSON.parse(response.body)
    data = {} unless data.is_a?(Hash)
    error = data["error"]
    text = error.is_a?(Hash) ? error["message"] : [error, data["error_description"]].compact.join(": ")
    text.presence || response.body.to_s[0, 200]
  rescue JSON::ParserError
    response.body.to_s[0, 200]
  end

  def self.token_cache = (@token_cache ||= {})

  private

  def access_token
    cache_key = [@key["client_email"], @scope]
    cached = self.class.token_cache[cache_key]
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
    self.class.token_cache[cache_key] = { token: token, until: 50.minutes.from_now }
    token
  end

  # A JWT signed with the service account's private key (RS256).
  def assertion(audience)
    # Dated a minute back, as Google's own libraries do, so a server clock a
    # little ahead of Google's is not refused; Google allows up to an hour.
    issued = Time.current.to_i - 60
    header = { alg: "RS256", typ: "JWT" }
    claims = { iss: @key.fetch("client_email"), scope: @scope, aud: audience, iat: issued, exp: issued + 3600 }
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
end
