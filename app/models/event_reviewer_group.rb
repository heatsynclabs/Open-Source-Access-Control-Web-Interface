# Keeps the events@ Google Group in step with the "Event reviewer" role:
# a reviewer's members-site email is in the group, so they get what is sent
# to events@ (new requests, replies, the morning list); someone no longer a
# reviewer is taken out. See docs/event-requests.md.
#
# users.events_group_email is the address the site put in the group (or
# found already there when the person was ticked). Only that address is
# ever taken out, so people who were never ticked (the Board, say) are left
# alone. Owners and managers of the group are never taken out by the site;
# the note on the profile says so.
#
# Runs when the role or the email changes (EventReviewerGroupJob), and again
# each morning from the daily check, which retries anything that failed.
# Without EVENTS_GROUP set (GoogleGroupClient.configured?) it does nothing.
class EventReviewerGroup
  # Namespace for the Postgres advisory lock that keeps two syncs of the
  # same person (a tick and a quick untick) from running at once.
  LOCK = 4_701

  # A tally of what happened, e.g. { added: 1, failed: 1 }.
  def self.sync_all(client: nil)
    return {} unless GoogleGroupClient.configured? || client
    client ||= GoogleGroupClient.new
    users = User.where(events_reviewer: true).or(User.where.not(events_group_email: nil))
    users.to_a.map { |user| sync(user, client: client) }.reject { |result| result == :unchanged }.tally
  end

  def self.sync(user, client: nil)
    return :off unless GoogleGroupClient.configured? || client
    User.transaction do
      User.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK}, #{user.id.to_i})")
      user.reload
      new(user, client || GoogleGroupClient.new).sync
    end
  rescue GoogleGroupClient::Error => e # a key that can't be read
    Rails.logger.error("events group: user #{user.id}: #{e.message}")
    user.update_columns(events_group_note: "Could not update #{GoogleGroupClient.group}: #{e.message}".truncate(250))
    :failed
  end

  # A deleted user's address, if the site had put it in the group.
  def self.forget(email, client: nil)
    return :off if email.blank? || !(GoogleGroupClient.configured? || client)
    client ||= GoogleGroupClient.new
    return :kept if %w[OWNER MANAGER].include?(client.role_of(email))
    client.remove(email)
  rescue GoogleGroupClient::Error => e
    Rails.logger.error("events group: could not take out #{email}: #{e.message}")
    :failed
  end

  def initialize(user, client)
    @user = user
    @client = client
  end

  # :added, :removed, :kept (an owner or manager left in), :unchanged or :failed.
  def sync
    want = @user.events_reviewer? && @user.email.present? ? @user.email.strip.downcase : nil
    have = @user.events_group_email
    if want == have
      # Nothing to do in Google. A note from an earlier failure is cleared;
      # the note on a manager left in stays.
      record(want, nil) unless @user.events_group_note.nil? || (want.nil? && @user.events_group_note == kept_note)
      return :unchanged
    end

    if want && want != have
      # The old address goes out first, then the new one comes in. Whatever
      # fails, events_group_email names every address the site has in the
      # group, so nothing is left there that the site has forgotten.
      if have
        take_out(have)
        record(nil, nil)
      end
      @client.add(want)
      record(want, nil)
      :added
    else
      result = take_out(have)
      record(nil, result == :kept ? kept_note : nil)
      result
    end
  rescue GoogleGroupClient::Error => e
    Rails.logger.error("events group: user #{@user.id}: #{e.message}")
    record(@user.events_group_email, "Could not update #{GoogleGroupClient.group}: #{e.message}. Tried again each morning.")
    :failed
  end

  private

  def take_out(email)
    return :kept if %w[OWNER MANAGER].include?(@client.role_of(email))
    @client.remove(email)
    :removed
  end

  def kept_note = "Left in #{GoogleGroupClient.group} because they manage the group."

  def record(email, note)
    @user.update_columns(events_group_email: email, events_group_note: note&.truncate(250))
  end
end
