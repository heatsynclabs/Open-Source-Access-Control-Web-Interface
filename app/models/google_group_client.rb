# Adds and removes members of one Google Group (events@) through the Cloud
# Identity Groups API, so ticking "Event reviewer" on a profile puts that
# person's email in the group and unticking takes it out
# (EventReviewerGroup).
#
# The service account is made an owner of that one group, which is all the
# access it needs: Google lets a group's owners manage its members, and it
# gets no admin role and no say over any other group.
#
# Settings (without EVENTS_GROUP the group is managed by hand):
#   EVENTS_GROUP                  the group's address, e.g. events@heatsynclabs.org.
#                                 On staging, a test group, never the real one.
#   GOOGLE_SERVICE_ACCOUNT_JSON   the same service account key as the calendar
class GoogleGroupClient
  Error = GoogleServiceAccount::Error

  SCOPE = "https://www.googleapis.com/auth/cloud-identity.groups".freeze
  API = "https://cloudidentity.googleapis.com/v1".freeze

  def self.configured?
    group.present? && ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].present?
  end

  def self.group = ENV["EVENTS_GROUP"].to_s.strip.downcase

  def initialize(group: self.class.group, key_json: ENV["GOOGLE_SERVICE_ACCOUNT_JSON"].to_s)
    @group = group
    @google = GoogleServiceAccount.new(key_json, scope: SCOPE)
  end

  def service_account = @google.email

  # Adds the email as an ordinary member. Already in the group is fine.
  def add(email)
    response = @google.request(:post, "#{API}/#{group_name}/memberships",
                               { preferredMemberKey: { id: email }, roles: [{ name: "MEMBER" }] })
    if response.is_a?(Net::HTTPSuccess)
      # The answer is an Operation, which can carry its own error.
      operation = @google.parse(response)
      error = operation["error"]
      raise Error, "Google could not add #{email}: #{error['message'] || error}" if error
      # Usually finished at once. If not, believe it only once it shows.
      return :added if operation["done"] || membership_name(email)
      raise Error, "Google has not finished adding #{email} yet"
    end
    # Google answers 409 when they are already in; check rather than trust the code.
    return :already if membership_name(email)
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}"
  end

  # "OWNER", "MANAGER", "MEMBER", or nil when the email is not in the group.
  def role_of(email)
    name = membership_name(email) or return nil
    response = @google.request(:get, "#{API}/#{name}")
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    roles = Array(@google.parse(response)["roles"]).map { |role| role["name"] }
    %w[OWNER MANAGER MEMBER].find { |role| roles.include?(role) } || "MEMBER"
  end

  # Takes the email out. Not in the group is fine.
  def remove(email)
    name = membership_name(email) or return :absent
    response = @google.request(:delete, "#{API}/#{name}")
    return :removed if response.is_a?(Net::HTTPSuccess)
    return :absent if response.code == "404"
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}"
  end

  # For `rails event_requests:check_google`: the group is there and the
  # service account is one of its owners.
  def check
    role = role_of(service_account)
    raise Error, "#{service_account} is not in #{@group}; add it as an owner" if role.nil?
    raise Error, "#{service_account} is a #{role.downcase} of #{@group}; make it an owner" unless role == "OWNER"
    "#{service_account} is an owner of #{@group}"
  end

  private

  # "groups/abc123": Google's name for the group, looked up once.
  def group_name
    @group_name ||= begin
      response = @google.request(:get, "#{API}/groups:lookup?groupKey.id=#{escape(@group)}")
      unless response.is_a?(Net::HTTPSuccess)
        raise Error, "Google answered #{response.code} for #{@group}: #{@google.error_text(response)} " \
                     "(is the service account an owner of the group?)"
      end
      @google.parse(response)["name"].presence or raise Error, "Google did not say which group #{@group} is"
    end
  end

  def still_owner?
    return @still_owner if defined?(@still_owner)
    role = role_of(service_account)
    raise Error, "#{service_account} is not an owner of #{@group} (it is #{role&.downcase || 'not in it'})" unless role == "OWNER"
    @still_owner = true
  end

  # "groups/abc123/memberships/xyz", or nil when the email is not a member.
  def membership_name(email)
    response = @google.request(:get, "#{API}/#{group_name}/memberships:lookup?memberKey.id=#{escape(email)}")
    return nil if response.code == "404"
    # For someone not in the group Google sometimes answers 403 "Permission
    # denied ... (or it may not exist)" instead. The same words come back if
    # the service account lost its owner role, so that is checked first:
    # otherwise an untick would quietly leave the person in the group.
    if response.code == "403" && @google.error_text(response).include?("may not exist")
      return nil if email.to_s.downcase == service_account.downcase # still_owner? says so plainly
      return nil if still_owner?
    end
    raise Error, "Google answered #{response.code}: #{@google.error_text(response)}" unless response.is_a?(Net::HTTPSuccess)
    @google.parse(response)["name"].presence
  end

  def escape(value) = ERB::Util.url_encode(value)
end
