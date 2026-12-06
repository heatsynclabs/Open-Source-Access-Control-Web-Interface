# Staging sends event request mail for real (EventRequestMailer). Every
# request in the database when the site starts was copied from production,
# made by a real person, so it notes where those end: their hosts are never
# emailed from staging. A restart without a fresh copy only makes it stricter.
Rails.application.config.after_initialize do
  EventRequestMailer.note_copied_requests if EventRequestMailer.real_login?
end
