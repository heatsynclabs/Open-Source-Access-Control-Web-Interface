# Tells events@ about a new request and sends the person who asked their
# receipt. Runs after the request is saved; if the mail server is down, the
# request stays in the queue with alerted_at empty and the daily check
# (EventRequest::DailyCheck) sends the alert again.
class EventRequestAlertJob < ActiveJob::Base
  def perform(request_id, receipt: true)
    request = EventRequest.find_by(id: request_id)
    return unless request && request.alerted_at.nil?

    begin
      EventRequestMailer.new_request(request).deliver_now
      request.update_columns(alerted_at: Time.current)
    rescue StandardError => e
      Rails.logger.error("event request #{request.reference}: alert to events@ failed: #{e.class}: #{e.message}")
      request.log!("alert_failed", "Members site") unless request.activities.where(kind: "alert_failed").exists?
      return
    end

    return unless receipt
    begin
      EventRequestMailer.received(request).deliver_now
    rescue StandardError => e
      Rails.logger.error("event request #{request.reference}: receipt failed: #{e.class}: #{e.message}")
    end
  end
end
