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

  test "a failure is noted and the morning run tries again" do
    person = user(reviewer: true)
    assert_equal :failed, EventReviewerGroup.sync(person, client: FakeGroup.new(fail_on: :add))
    assert_nil person.reload.events_group_email
    assert_includes person.events_group_note, "Not Authorized"

    group = FakeGroup.new
    assert_equal 1, EventReviewerGroup.sync_all(client: group)
    assert_equal person.email.downcase, person.reload.events_group_email
    assert_nil person.events_group_note
    assert_equal 0, EventReviewerGroup.sync_all(client: group)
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
    assert_equal 0, EventReviewerGroup.sync_all
  end
end
