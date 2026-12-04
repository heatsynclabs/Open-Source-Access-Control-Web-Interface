namespace :event_requests do
  desc "Resend missed alerts, email events@ the open requests, send anything over 3 days to the backup"
  task daily: :environment do
    puts EventRequest::DailyCheck.run
  end
end
