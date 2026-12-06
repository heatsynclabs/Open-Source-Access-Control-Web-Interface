require "test_helper"

# The events@ Google Group follows the reviewer role. Google is a fake that
# keeps the group's members in a hash.
class EventReviewerGroupTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  class FakeGroup
    attr_reader :members, :calls

    def initialize(members = {}, fail_on: nil)
      @members = members
      @fail_on = fail_on
      @calls = []
    end

    def add(email)
      step(:add, email)
      return :already if @members.key?(email)
      @members[email] = "MEMBER"
      :added
    end

    def role_of(email)
      step(:role_of, email)
      @members[email]
    end

    def remove(email)
      step(:remove, email)
      @members.delete(email) ? :removed : :absent
    end

    private

    def step(name, email)
      @calls << [name, email]
      raise GoogleGroupClient::Error, "Google answered 403: Not Authorized" if @fail_on == name
    end
  end

  def user(reviewer: false, email: "#{SecureRandom.hex(4)}@Example.com")
    record = User.new(name: "Rae Viewer", email: email, password: "password", postal_code: "85201",
                      current_skills: "x", desired_skills: "x", marketing_source: "x", events_reviewer: reviewer)
    record.define_singleton_method(:send_new_user_email) {}
    record.save!
    record
  end

  test "ticking adds the email, unticking takes it out" do
    group = FakeGroup.new
    person = user(reviewer: true)
    assert_equal :added, EventReviewerGroup.sync(person, client: group)
    email = person.email.downcase
    assert_equal "MEMBER", group.members[email]
    assert_equal email, person.reload.events_group_email

    person.update!(events_reviewer: false)
    assert_equal :removed, EventReviewerGroup.sync(person, client: group)
    assert_empty group.members
    assert_nil person.reload.events_group_email
    assert_nil person.events_group_note
  end

  test "someone already in the group counts as added, and comes out when unticked" do
    person = user(reviewer: true)
    group = FakeGroup.new({ person.email.downcase => "MEMBER" })
    EventReviewerGroup.sync(person, client: group)
    assert_equal person.email.downcase, person.reload.events_group_email
    person.update!(events_reviewer: false)
    EventReviewerGroup.sync(person, client: group)
    assert_empty group.members
  end

  test "a manager of the group is never taken out" do
    person = user(reviewer: true)
    group = FakeGroup.new({ person.email.downcase => "MANAGER" })
    EventReviewerGroup.sync(person, client: group)
    person.update!(events_reviewer: false)
    assert_equal :kept, EventReviewerGroup.sync(person, client: group)
    assert_equal "MANAGER", group.members[person.email.downcase]
    assert_includes person.reload.events_group_note, "manage the group"
    assert_equal :unchanged, EventReviewerGroup.sync(person, client: group)
  end

  test "people the site did not add are left alone" do
    group = FakeGroup.new({ "board@heatsynclabs.org" => "MEMBER" })
    user(reviewer: false)
    EventReviewerGroup.sync_all(client: group)
    assert_equal({ "board@heatsynclabs.org" => "MEMBER" }, group.members)
    assert_empty group.calls
  end

  test "a new email moves the membership" do
    group = FakeGroup.new
    person = user(reviewer: true, email: "old@example.com")
    EventReviewerGroup.sync(person, client: group)
    person.update!(email: "new@example.com")
    assert_equal :added, EventReviewerGroup.sync(person, client: group)
    assert_equal({ "new@example.com" => "MEMBER" }, group.members)
  end

  test "a failed email move never leaves an address the site has forgotten" do
    person = user(reviewer: true, email: "old@example.com")
    EventReviewerGroup.sync(person, client: FakeGroup.new)
    person.update!(email: "new@example.com")

    # The old one would not come out: nothing changed, it is tried again.
    group = FakeGroup.new({ "old@example.com" => "MEMBER" }, fail_on: :remove)
    assert_equal :failed, EventReviewerGroup.sync(person, client: group)
    assert_equal "old@example.com", person.reload.events_group_email
    assert_equal({ "old@example.com" => "MEMBER" }, group.members)

    # The old one came out but the new one would not go in: the site knows of neither.
    group = FakeGroup.new({ "old@example.com" => "MEMBER" }, fail_on: :add)
    assert_equal :failed, EventReviewerGroup.sync(person, client: group)
    assert_nil person.reload.events_group_email
    assert_empty group.members

    # Unticked before the retry: nothing is left in the group.
    person.update!(events_reviewer: false)
    group = FakeGroup.new
    assert_equal :unchanged, EventReviewerGroup.sync(person, client: group)
    assert_empty group.calls
    assert_nil person.reload.events_group_note
  end

  test "a failure is noted and the morning run tries again" do
    person = user(reviewer: true)
    assert_equal :failed, EventReviewerGroup.sync(person, client: FakeGroup.new(fail_on: :add))
    assert_nil person.reload.events_group_email
    assert_includes person.events_group_note, "Not Authorized"

    group = FakeGroup.new
    assert_equal({ added: 1 }, EventReviewerGroup.sync_all(client: group))
    assert_equal person.email.downcase, person.reload.events_group_email
    assert_nil person.events_group_note
    assert_equal({}, EventReviewerGroup.sync_all(client: group))
  end

  test "a deleted reviewer comes out of the group" do
    group = FakeGroup.new({ "gone@example.com" => "MEMBER" })
    assert_equal :removed, EventReviewerGroup.forget("gone@example.com", client: group)
    assert_empty group.members
  end

  test "changing the role or deleting the user queues the sync" do
    person = user(reviewer: false)
    assert_enqueued_with(job: EventReviewerGroupJob, args: [person.id]) { person.update!(events_reviewer: true) }
    assert_no_enqueued_jobs(only: EventReviewerGroupJob) { person.update!(name: "Rae V") }
    person.update_columns(events_group_email: "rae@example.com")
    assert_enqueued_with(job: EventReviewerGroupJob, args: [person.id, "rae@example.com"]) { person.destroy }
  end

  test "without EVENTS_GROUP nothing happens" do
    person = user(reviewer: true)
    assert_equal :off, EventReviewerGroup.sync(person)
    assert_equal({}, EventReviewerGroup.sync_all)
  end

  test "a key that can't be read is noted on the profile" do
    person = user(reviewer: true)
    ENV["EVENTS_GROUP"], ENV["GOOGLE_SERVICE_ACCOUNT_JSON"] = "events-test@example.org", "not a key"
    assert_equal :failed, EventReviewerGroup.sync(person)
    assert_includes person.reload.events_group_note, "is not a JSON key"
  ensure
    ENV.delete("EVENTS_GROUP")
    ENV.delete("GOOGLE_SERVICE_ACCOUNT_JSON")
  end

  test "merging accounts does not carry the group address over" do
    keeper = user(reviewer: false)
    other = user(reviewer: false)
    other.update_columns(events_group_email: "other@example.com", events_group_note: "x")
    keeper.absorb_user(other)
    assert_nil keeper.reload.events_group_email
  end

  # The real client against canned Google answers.
  def reply(klass, code, body)
    klass.new("1.1", code, "").tap { |r| r.instance_variable_set(:@body, body.to_json); r.instance_variable_set(:@read, true) }
  end

  def client_with(answers)
    client = GoogleGroupClient.new(group: "events-test@example.org", key_json: { client_email: "bot@x.iam.gserviceaccount.com" }.to_json)
    calls = []
    client.instance_variable_get(:@google).define_singleton_method(:request) do |verb, url, body = nil|
      calls << [verb, url, body]
      answers.call(verb, url)
    end
    [client, calls]
  end

  test "the group client speaks the Cloud Identity Groups API" do
    group = reply(Net::HTTPOK, "200", { name: "groups/g1" })
    missing = reply(Net::HTTPNotFound, "404", { error: { message: "Not found" } })
    member = reply(Net::HTTPOK, "200", { name: "groups/g1/memberships/m1" })

    client, calls = client_with(lambda do |verb, url|
      next group if url.include?("groups:lookup")
      next missing if url.include?("memberships:lookup")
      reply(Net::HTTPOK, "200", { done: true })
    end)
    assert_equal :added, client.add("Rae@Example.com")
    assert_equal({ preferredMemberKey: { id: "Rae@Example.com" }, roles: [{ name: "MEMBER" }] }, calls.last[2])
    assert calls.last[1].end_with?("/groups/g1/memberships"), calls.last[1]
    assert_includes calls.first[1], "groupKey.id=events-test%40example.org"
    assert_nil client.role_of("rae@example.com")
    assert_equal :absent, client.remove("rae@example.com")

    client, = client_with(lambda do |verb, url|
      next group if url.include?("groups:lookup")
      next member if url.include?("memberships:lookup")
      next reply(Net::HTTPConflict, "409", { error: { message: "already exists" } }) if verb == :post
      next reply(Net::HTTPOK, "200", { roles: [{ name: "MEMBER" }, { name: "OWNER" }] }) if verb == :get
      reply(Net::HTTPOK, "200", { done: true })
    end)
    assert_equal :already, client.add("rae@example.com")
    assert_equal "OWNER", client.role_of("rae@example.com")
    assert_equal :removed, client.remove("rae@example.com")
    assert_equal "bot@x.iam.gserviceaccount.com is an owner of events-test@example.org", client.check

    maybe_missing = reply(Net::HTTPForbidden, "403", { error: { message: "Error(2028): Permission denied for resource x (or it may not exist)." } })
    owner = reply(Net::HTTPOK, "200", { name: "groups/g1/memberships/bot", roles: [{ name: "MEMBER" }, { name: "OWNER" }] })
    client, = client_with(lambda do |verb, url|
      next group if url.include?("groups:lookup")
      next owner if url.include?("bot%40x") || url.end_with?("/memberships/bot")
      next maybe_missing if url.include?("memberships:lookup")
      reply(Net::HTTPOK, "200", { done: true, error: { message: "Member restrictions" } })
    end)
    assert_nil client.role_of("rae@example.com")
    assert_equal :absent, client.remove("rae@example.com")
    error = assert_raises(GoogleGroupClient::Error) { client.add("rae@example.com") }
    assert_includes error.message, "Member restrictions"

    # The same 403 when the service account is no longer an owner: an error, not "absent".
    client, = client_with(lambda do |verb, url|
      next group if url.include?("groups:lookup")
      next maybe_missing if url.include?("memberships:lookup")
      reply(Net::HTTPOK, "200", { done: true })
    end)
    error = assert_raises(GoogleGroupClient::Error) { client.remove("rae@example.com") }
    assert_includes error.message, "is not an owner"

    # An add Google has not finished counts only once the member shows.
    client, = client_with(lambda do |verb, url|
      next group if url.include?("groups:lookup")
      next missing if url.include?("memberships:lookup")
      reply(Net::HTTPOK, "200", { done: false, name: "operations/o1" })
    end)
    error = assert_raises(GoogleGroupClient::Error) { client.add("rae@example.com") }
    assert_includes error.message, "not finished"

    client, = client_with(->(*) { reply(Net::HTTPForbidden, "403", { error: { message: "Permission denied" } }) })
    error = assert_raises(GoogleGroupClient::Error) { client.add("rae@example.com") }
    assert_includes error.message, "is the service account an owner"
  end

  test "the key can be pasted as JSON or base64" do
    json = { client_email: "bot@x.iam.gserviceaccount.com" }.to_json
    assert_equal "bot@x.iam.gserviceaccount.com", GoogleServiceAccount.new(json, scope: "s").email
    assert_equal "bot@x.iam.gserviceaccount.com", GoogleServiceAccount.new(Base64.strict_encode64(json), scope: "s").email
    assert_raises(GoogleServiceAccount::Error) { GoogleServiceAccount.new("nonsense", scope: "s") }
  end
end
