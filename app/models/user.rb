class User < ActiveRecord::Base
  include Gravtastic
  gravtastic :size => 150, :default => ""

  # Include default devise modules. Others available are:
  # :token_authenticatable, :confirmable,
  # :lockable, :timeoutable and :omniauthable
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :trackable, :validatable

  belongs_to :oriented_by, foreign_key: :oriented_by_id, class_name: "User"
  has_many :cards
  has_many :user_certifications
  has_many :certifications, :through => :user_certifications
  has_many :contracts
  has_many :payments
  has_many :macs
  has_many :resources

  scope :volunteer, -> { where('member_level >= 10 AND member_level < 25') }
  scope :active, -> { where('member_level >= 10') }
  scope :paying, -> { joins(:payments).where("payments.date > ?", (DateTime.now - 90.days)).uniq }

  validates_format_of [:twitter_url, :facebook_url, :github_url, :website_url], :with => URI::regexp(%w(http https)), :allow_blank => true

  validates :email, uniqueness: true
  validates_format_of :email, :without => /\.ru\z/
  validates_presence_of :name
  # The profile fields a member supplies at sign-up (postal code, skills, how they
  # heard of us) are required only on create, so they still gate sign-up but do not
  # block later saves - a password reset, or an admin edit - for accounts created
  # before these fields existed and that never had them filled in.
  validates_presence_of [:postal_code, :current_skills, :desired_skills, :marketing_source], :on => :create

  after_create :send_new_user_email

  # Event reviewers are kept in the events@ Google Group (EventReviewerGroup).
  after_commit :sync_events_group, on: [:create, :update],
               if: -> { saved_change_to_events_reviewer? || (saved_change_to_email? && events_group_email.present?) }
  after_commit :forget_events_group, on: :destroy, if: -> { events_group_email.present? }

  def absorb_user(user_to_absorb)
    # copy all attributes except email, password, name, and anything that isn't blank on the destination
    user_to_absorb.attributes.each_pair {|k,v|
      unless (v.nil? || k == :id || k == :email || k == :password || k == :name || k == :password_confirmation || k == :hidden || k == 'hidden' || k == :encrypted_password || k.to_s.start_with?('events_group_') || !self.attributes[k].blank? )
        Rails.logger.info "Updating "+k.to_s+" from "+self[k].to_s
        self[k] = v
        Rails.logger.info "Updated "+k.to_s+" to "+self[k].to_s
      end
    }

    self.save!

    user_to_absorb.cards.each {|card|
      Rails.logger.info "CARD BEFORE: "+card.inspect
      card.user_id = self.id
      card.save!
      Rails.logger.info "CARD AFTER: "+card.inspect
    }
    user_to_absorb.user_certifications.each {|user_cert|
      Rails.logger.info "CERT BEFORE: "+user_cert.inspect
      user_cert.user_id = self.id
      user_cert.save!
      Rails.logger.info "CERT AFTER: "+user_cert.inspect
    }
    user_to_absorb.payments.each {|payment|
      Rails.logger.info "PAYMENT BEFORE: "+payment.inspect
      payment.user_id = self.id
      payment.amount = 0 if payment.amount.nil? # Bypass validation on amount
      payment.save!
      Rails.logger.info "PAYMENT AFTER: "+payment.inspect
    }

    user_to_absorb.destroy
  end

  # "Ada L." for "Ada Lovelace": enough to know who, for pages every member sees.
  def short_name
    first, *rest = name.to_s.split
    rest.any? ? "#{first} #{rest.last[0]}." : first.to_s
  end

  def card_access_enabled
    # If the user has at least one card with permission level 1, they have access
    self.cards.where(:card_permissions => 1).count > 0
  end

  def name_with_email_and_visibility
    if hidden then
      "#{name} (#{email}) HIDDEN"
    else
      "#{name} (#{email})"
    end
  end

  def name_with_payee_and_member_level
    if payee.blank? then
      "#{name} - #{member_level_string}"
    else
      "#{payee} for #{name} - #{member_level_string}"
    end
  end

  def member_level_string
    case self.member_level.to_i
    when 0
      "None"
    when 1
      "Unable"
    when 10..24
      "Volunteer"
    when 25..49
      "Associate ($25)"
    when 50..99
      "Basic ($50)"
    when 100..999
      "Plus ($100)"
    end
  end

  def self.member_levels
    {20 => "Associate", 25 => "Associate", 35 => "Associate", 50 => "Basic", 75 => "Basic", 80 => 'Basic', 100 => "Plus"}
  end

  def payment_status
    results = payment_status_calculation
    return results[:paid]
  end

  def member_status
    results = member_status_calculation
    return results[:rank]
  end

  def member_status_symbol
    results = member_status_calculation
    return "<img src='/#{results[:icon]}#{results[:flair]}-coin.png' title='#{results[:message]}' class='member-status-symbol' />"
  end

  def last_payment_date
    # use the already-loaded association when eager-loaded to avoid an N+1 query
    payments.loaded? ? payments.map(&:date).compact.max : payments.maximum(:date)
  end

  def payments_count
    payments.loaded? ? payments.length : self.payments.count
  end

  def delinquency
    if payments_count > 0
      paydate = last_payment_date
      (Date.today - paydate).to_i
    else
      (Date.today - self.created_at.to_date).to_i
    end
  end

  def send_email(from_user,subject,body)
    Rails.logger.info UserMailer.email(self,from_user,subject,body).deliver
  end

  def has_certification?(cert_slug)
   if self.certifications.find_by_slug(cert_slug)
     true
   else
     false
   end
  end

  def contract_date
    self.contracts.first.signed_at unless self.contracts.blank?
  end

private
  def send_new_user_email
    Rails.logger.info UserMailer.new_user_email(self).deliver
  end

  def member_status_calculation
    # Begin output buffer
    message = ""
    icon = ""
    flair = ""
    rank = 0

    # First status item is level
    case self.member_level.to_i
    when 0..9
      if payments_count > 0 then
        message = "Former Member (#{(DateTime.now - last_payment_date).to_i/30} months ago)"
        icon = :timeout
        rank = 1
      else
        message = "Not a Member"
        icon = :no
        rank = 0
      end
    when 10..24
      message = "Volunteer"
      icon = :heart
      rank = 101
    when 25..49
      message = member_level_string
      icon = :copper
      rank = 250
    when 50..99
      message = member_level_string
      icon = :silver
      rank = 500
    when 100..999
      message = member_level_string
      icon = :gold
      rank = 1000
    end

    payment_results = payment_status_calculation
    flair = payment_results[:flair]
    rank = rank/10 unless payment_results[:paid]
    message = payment_results[:message] unless payment_results[:message].blank?

    return {:message => message, :icon => icon, :flair => flair, :rank => rank}
  end

  def payment_status_calculation
    flair = ""
    message = ""
    paid = true

    # Second status item is payment status
    case self.member_level.to_i
    when 25..999
      # There are payments
      if payments_count > 0 then
        # They're on time
        if last_payment_date > (DateTime.now - 60.days)
          flair = "-paid"
          paid = true
        else
          message = "Last Payment #{(DateTime.now - last_payment_date).to_i/30} months ago"
          paid = false
        end
      else
        message = "No Payments Recorded"
        paid = false
      end
    end
    return {:message => message, :paid => paid, :flair => flair}
  end

  private

  def sync_events_group
    EventReviewerGroupJob.perform_later(id)
  end

  def forget_events_group
    EventReviewerGroupJob.perform_later(id, events_group_email)
  end
end
