class EventRequest
  # The morning check, run once a day by `rails event_requests:daily`
  # (a Coolify scheduled task on production):
  #
  # 1. Any request whose alert to events@ never went is sent again.
  # 2. events@ gets the list of everything still open, everything approved
  #    but not yet on the calendar (unless its date has passed), and what the
  #    people who asked wrote, changed or withdrew in the last day (a second
  #    copy, in case an email went missing). Nothing waiting and nothing new,
  #    no email.
  # 3. Anything open longer than ESCALATE_AFTER goes to the backup
  #    (Setting.event_requests_backup), once per request.
  # 4. The events@ Google Group is brought in step with the reviewer role,
  #    retrying any change that failed (EventReviewerGroup).
  #
  # Returns a line for the task's log.
  class DailyCheck
    # A little more than a day, so a run a few minutes late misses nothing.
    HEARD_SINCE = 25.hours

    def self.run = new.run

    def run
      resent = resend_alerts
      open = EventRequest.open_requests.includes(:reviewer).oldest_first.to_a
      awaiting = EventRequest.awaiting_calendar.still_ahead.oldest_first.to_a
      heard = EventRequestActivity.where(kind: %w[reply edited resubmitted withdrawn], created_at: HEARD_SINCE.ago..)
                                  .includes(:event_request).order(:created_at, :id).to_a
      # Each step goes ahead even if one before it failed (the mail server
      # down, a mistyped backup address); the log line says what did not go.
      list = step("daily list") do
        (open.any? || awaiting.any? || heard.any?) ? (EventRequestMailer.daily(open, awaiting, heard).deliver_now && "sent") : "nothing to send"
      end
      escalated = step("backup") { escalate(open.select(&:overdue?)) }
      group = sync_group
      "event requests: #{open.size} open, #{awaiting.size} awaiting the calendar, #{resent} alerts resent, " \
        "daily list #{list}, #{escalated} sent to the backup, #{group}"
    end

    private

    def step(name)
      yield
    rescue StandardError => e
      Rails.logger.error("event requests daily: #{name} failed: #{e.class}: #{e.message}")
      "not sent (#{e.class})"
    end

    # The receipt goes too: the job sends it only after the alert, so a
    # request events@ never heard about never had its receipt either.
    def resend_alerts
      missed = EventRequest.open_requests.where(alerted_at: nil).where(created_at: ...10.minutes.ago).to_a
      missed.each { |request| EventRequestAlertJob.perform_now(request.id) }
      missed.size
    end

    def sync_group
      return "events group managed by hand" unless GoogleGroupClient.configured?
      tally = EventReviewerGroup.sync_all
      tally.empty? ? "events group up to date" : "events group: #{tally.map { |result, count| "#{count} #{result}" }.join(', ')}"
    rescue GoogleGroupClient::Error => e
      Rails.logger.error("events group: #{e.message}")
      "events group not checked: #{e.message}"
    end

    def escalate(overdue)
      to = Setting.event_requests_backup.to_s.strip
      fresh = overdue.select { |request| request.escalated_at.nil? }
      return 0 if to.blank? || fresh.empty?
      EventRequestMailer.escalation(fresh, to).deliver_now
      fresh.each do |request|
        request.update_columns(escalated_at: Time.current)
        request.log!("escalated", "Members site")
      end
      fresh.size
    end
  end
end
