# Adds and removes members of one Google Group (events@) through the Admin
# SDK Directory API, so ticking "Event reviewer" on a profile puts that
# person's email in the group and unticking takes it out
# (EventReviewerGroup).
#
# Settings (all optional; without EVENTS_GROUP the group is managed by hand):
#   EVENTS_GROUP                  the group's address, e.g. events@heatsynclabs.org.
#                                 On staging, a test group, never the real one.
#   GOOGLE_SERVICE_ACCOUNT_JSON   the same service account key as the calendar
#   GOOGLE_ADMIN_SUBJECT          only for a key given domain-wide delegation:
#                                 the Workspace admin it acts as. Leave it out
#                                 when the service account was given the
#                                 Groups Admin role in the Admin console.
#
# Only the group membership scope is asked for.
class GoogleGroupClient
  Error = GoogleServiceAccount::Error

  SCOPE = "https://www.googleapis.com/auth/admin.directory.group.member".freeze
  API = "https://admin.googleapis.com/admin/directory/v1".freeze

  def self.configured?
    group.present? && ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].present?
  end

  def self.group = ENV["EVENTS_GROUP"].to_s.strip.downcase

  def initialize(group: self.class.group, key_json: ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].to_s,
                 subject: ENV["GOOGLE_ADMIN_SUBJECT"])
    @group = group
    @google = GoogleServiceAccount.new(key_json, scope: SCOPE, subject: subject)
  end

  # Adds the email as an ordinary member. Already in the group is fine.
  def add(email)
    response = @google.request(:post, members_url, { email: email, role: "MEMBER" })
    return :added if response.is_a?(Net::HTTPSuccess)
    return :already if response.code == "409"
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}"
  end

  # "OWNER", "MANAGER", "MEMBER", or nil when the email is not in the group.
  def role_of(email)
    response = @google.request(:get, "#{members_url}/#{escape(email)}")
    return nil if response.code == "404"
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    @google.parse(response)["role"]
  end

  # Takes the email out. Not in the group is fine.
  def remove(email)
    response = @google.request(:delete, "#{members_url}/#{escape(email)}")
    return :removed if response.is_a?(Net::HTTPSuccess)
    return :absent if response.code == "404"
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}"
  end

  private

  def members_url = "#{API}/groups/#{escape(@group)}/members"

  def escape(value) = ERB::Util.url_encode(value)
end
