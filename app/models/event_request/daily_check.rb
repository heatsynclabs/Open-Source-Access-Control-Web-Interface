class EventRequest
  # The morning check, run once a day by `rails event_requests:daily`
  # (a Coolify scheduled task on production):
  #
  # 1. Any request whose alert to events@ never went is sent again.
  # 2. events@ gets the list of everything still open and everything approved
  #    but not yet on the calendar. Nothing waiting, no email.
  # 3. Anything open longer than ESCALATE_AFTER goes to the backup
  #    (Setting.event_requests_backup), once per request.
  #
  # Returns a line for the task's log.
  class DailyCheck
    def self.run = new.run

    def run
      resent = resend_alerts
      open = EventRequest.open_requests.includes(:reviewer).oldest_first.to_a
      awaiting = EventRequest.awaiting_calendar.oldest_first.to_a
      EventRequestMailer.daily(open, awaiting).deliver_now if open.any? || awaiting.any?
      escalated = escalate(open.select(&:overdue?))
      "event requests: #{open.size} open, #{awaiting.size} awaiting the calendar, #{resent} alerts resent, #{escalated} sent to the backup"
    end

    private

    def resend_alerts
      missed = EventRequest.where(alerted_at: nil).where(created_at: ...10.minutes.ago).where.not(status: "withdrawn").to_a
      missed.each { |request| EventRequestAlertJob.perform_now(request.id, receipt: false) }
      missed.size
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
