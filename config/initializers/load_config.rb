APP_CONFIG = YAML.load_file("#{Rails.root}/config/config.yml")[Rails.env]

# Tests keep the :test delivery method (config/environments/test.rb), so
# nothing a test sends reaches a mail server.
ActionMailer::Base.delivery_method = :smtp unless Rails.env.test?
ActionMailer::Base.smtp_settings = {
   :tls => APP_CONFIG['smtp_tls'],
   :address => APP_CONFIG['smtp_address'],
   :port => APP_CONFIG['smtp_port'],
   :domain => APP_CONFIG['smtp_domain'],
   :authentication => APP_CONFIG['smtp_authentication'],
   :user_name => APP_CONFIG['smtp_user'],
   :password => APP_CONFIG['smtp_password']
 }

