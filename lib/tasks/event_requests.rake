namespace :event_requests do
  desc "Resend missed alerts, email events@ the open requests, send anything over 3 days to the backup"
  task daily: :environment do
    puts EventRequest::DailyCheck.run
  end

  desc "Put event reviewers in the events@ group and take former ones out, now (the daily task does it too)"
  task sync_group: :environment do
    abort "EVENTS_GROUP or GOOGLE_SERVICE_ACCOUNT_JSON is not set" unless GoogleGroupClient.configured?
    tally = EventReviewerGroup.sync_all
    puts tally.empty? ? "#{GoogleGroupClient.group} is up to date" : tally.map { |result, count| "#{count} #{result}" }.join(", ")
  end

  desc "Check the Google settings: the key, the calendar, the events@ group. Changes nothing"
  task check_google: :environment do
    checks = {
      "calendar" => [GoogleCalendarClient.configured?, -> { GoogleCalendarClient.new.check }, "GOOGLE_CALENDAR_ID"],
      "group" => [GoogleGroupClient.configured?, -> { GoogleGroupClient.new.check }, "EVENTS_GROUP"],
    }
    ok = true
    checks.each do |name, (configured, check, setting)|
      unless configured
        puts "#{name}: off (#{setting} or GOOGLE_SERVICE_ACCOUNT_JSON not set)"
        next
      end
      puts "#{name}: ok, #{check.call}"
    rescue GoogleServiceAccount::Error => e
      ok = false
      puts "#{name}: PROBLEM, #{e.message}"
    end
    exit 1 unless ok
  end
end
