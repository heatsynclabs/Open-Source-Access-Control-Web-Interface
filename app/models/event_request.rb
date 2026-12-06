# A proposed event: sent from the public form (/events/propose) by anyone,
# member or not, and worked through by the lab's event reviewers
# (/event_requests). See docs/event-requests.md.
#
# The request is saved before any email goes out, so a missed email can only
# delay a request, never lose it: the daily check (rails event_requests:daily)
# resends any alert that did not go, sends events@ the list of everything
# still open, and tells the backup about anything open longer than
# ESCALATE_AFTER.
class EventRequest < ActiveRecord::Base
  STATUSES = %w[submitted in_review approved declined withdrawn].freeze
  OPEN = %w[submitted in_review].freeze
  CLOSED = %w[approved declined withdrawn].freeze
  # Closed, but the person who asked can change it and send it again from
  # their status link. An approved one can't: it may be on the calendar, so
  # changes go through the reviewers.
  RESUBMITTABLE = %w[declined withdrawn].freeze

  REPEATS = {
    "once" => "Just once",
    "weekly" => "Every week",
    "every_2_weeks" => "Every 2 weeks",
    "monthly" => "Once a month, same week and day",
    "other" => "Something else (say below)",
  }.freeze

  # What kind of event: the label, and a line that says what fits. A class
  # gets the class questions (certification, prerequisite) and their
  # checklist lines; the others don't.
  EVENT_TYPES = {
    "class" => ["Class or workshop", "People learn a skill or make something."],
    "meetup" => ["Meetup or group", "A group that meets: a users group, study group, club or book club."],
    "social" => ["Social or open night", "Game night, craft night, a party, a hangout."],
    "talk" => ["Talk or demo", "Someone presents or shows something; people watch and ask."],
    "other" => ["Something else", "Say what it is in the description."],
  }.freeze

  # The old form's choices, kept as they were.
  AGES = ["None", "Under 10", "10-18", "18+"].freeze

  # What a reviewer looks at before saying yes. Guidance, not a gate: each
  # tick is kept with who ticked it.
  # Every line; checklist_items picks the ones for this request.
  CHECKLIST = {
    "mission" => "Fits the lab's non-profit educational mission",
    "calendar" => "No clash on the calendar (see That day at the lab)",
    "opener" => "Someone with a card can open the lab and stay for it",
    "outcome" => "Says what people will make or learn",
    "about" => "Says what happens and who it is for",
    "certifies" => "Says whether it certifies anyone on a tool",
    "prerequisite" => "Says the prerequisite, or that there is none",
    "cost" => "States the cost, or that it is free",
    "split" => "Paid class: the host knows 70% of the profit goes to them, 30% to the lab",
    "money" => "Paid event: who gets the money is agreed with the lab (the 70/30 split is the rule for classes)",
  }.freeze
  CLASS_ONLY = %w[outcome certifies prerequisite split].freeze

  ESCALATE_AFTER = 3.days
  LOCATION = "HeatSync Labs, 108 W Main St, Mesa, AZ 85201".freeze

  has_secure_token :public_token
  belongs_to :user, optional: true
  belongs_to :reviewer, class_name: "User", optional: true
  belongs_to :decided_by, class_name: "User", optional: true
  belongs_to :published_by, class_name: "User", optional: true
  has_many :activities, -> { order(:created_at, :id) }, class_name: "EventRequestActivity"

  scope :open_requests, -> { where(status: OPEN) }
  scope :oldest_first, -> { order(:submitted_at, :id) }
  scope :awaiting_calendar, -> { where(status: "approved", published_at: nil) }
  scope :overdue, -> { open_requests.where(submitted_at: ...ESCALATE_AFTER.ago) }
  # A date still to come: the first one, or for a repeat, its end (or no end).
  scope :still_ahead, lambda {
    today = Time.zone.today
    where(starts_on: today..).or(where.not(repeats: "once").where(repeat_until: nil))
                             .or(where.not(repeats: "once").where(repeat_until: today..))
  }

  normalizes :contact_email, with: ->(email) { email.strip.downcase }
  normalizes :title, :contact_name, :contact_phone, :cost_nonmember, :cost_member, :minimum_age,
             :repeat_notes, :registration_url, :certifies_on, :prerequisites, with: ->(value) { value.squish.presence }

  # Yes/no answers sent empty are a no, never a database error.
  before_validation { self.host_needed = false if host_needed.nil? }
  before_validation { self.dates_flexible = false if dates_flexible.nil? }
  before_validation(on: :create) { self.submitted_at ||= Time.current }
  before_validation :drop_class_answers

  validates :contact_name, :contact_email, :title, :starts_on, :start_time, :duration_hours, :description, presence: true
  validates :contact_phone, presence: true, on: :public_form
  validates :contact_email, format: { with: URI::MailTo::EMAIL_REGEXP, message: "does not look like an email address" }, allow_blank: true
  validates :start_time, format: { with: /\A([01]\d|2[0-3]):[0-5]\d\z/, message: "should be a time like 19:00" }, allow_blank: true
  validates :duration_hours, numericality: { greater_than: 0, less_than_or_equal_to: 24 }, allow_blank: true
  validates :max_participants, numericality: { only_integer: true, greater_than: 0, less_than: 10_000 }, allow_blank: true
  validates :status, inclusion: { in: STATUSES }
  validates :event_type, inclusion: { in: EVENT_TYPES.keys, message: "needs choosing" }
  validates :repeats, inclusion: { in: REPEATS.keys }
  validates :registration_url, format: { with: %r{\Ahttps?://[^\s<>"']+\z}i, message: "should start with https://" }, allow_blank: true
  validates :title, length: { maximum: 120 }
  validates :contact_name, :contact_email, :contact_phone, :cost_nonmember, :cost_member, :minimum_age,
            :repeat_notes, :certifies_on, :prerequisites, length: { maximum: 200 }
  validates :registration_url, length: { maximum: 500 }
  validates :description, :other_info, :needs_from_lab, length: { maximum: 5000 }
  validate :starts_in_the_future, on: :public_form
  validate :repeat_until_after_start

  def self.reference_for(id) = format("E%04d", id)

  def reference = self.class.reference_for(id)

  def open? = OPEN.include?(status)
  def closed? = CLOSED.include?(status)
  def approved? = status == "approved"
  def resubmittable? = RESUBMITTABLE.include?(status)
  # The person who asked can change it: while it waits, or to send it again.
  def changeable? = open? || resubmittable?
  def on_calendar? = published_at.present?

  def starts_at
    return nil unless starts_on && start_time.to_s.match?(/\A\d\d:\d\d\z/)
    hour, minute = start_time.split(":").map(&:to_i)
    Time.zone.local(starts_on.year, starts_on.month, starts_on.day, hour, minute)
  end

  def ends_at
    starts_at && duration_hours && starts_at + (duration_hours.to_f * 3600).round
  end

  def repeating? = repeats != "once"

  # "Every week", or for "something else" what the person wrote.
  def repeats_label
    label = if repeats == "other"
              repeat_notes ? "Repeats: #{repeat_notes}" : "Repeats (how is to be agreed)"
            else
              REPEATS.fetch(repeats, repeats)
            end
    label = "#{label}, until #{repeat_until.strftime('%b %-d, %Y')}" if repeating? && repeat_until
    label
  end

  # Blank, zero or "free": nothing to pay. Anything else, numbers or words
  # ("pay what you can"), is a cost.
  def self.free_cost?(value)
    value.to_s.strip.match?(%r{\A(\$?\s*0+(\.0+)?|free|none|no charge|n/?a)?\z}i)
  end

  # The label inside a sentence: "every week, until Dec 31, 2027".
  def repeats_phrase
    label = repeats_label
    label[0].downcase + label[1..]
  end

  # Its date has gone by (the first date, for a repeat).
  def date_passed? = starts_on.present? && starts_on < Time.zone.today

  def paid?
    [cost_nonmember, cost_member].any? { |cost| !self.class.free_cost?(cost) }
  end

  # "$25 ($20 for members)", "$25 (free for members)", "Free", or the words
  # given ("pay what you can").
  def cost_text
    return "Free" unless paid?
    non, mem = cost_label(cost_nonmember), cost_label(cost_member)
    return non if mem.nil? || mem == non
    return "#{mem} for members" if non.nil?
    "#{non} (#{mem == 'Free' ? 'free' : mem} for members)"
  end

  def self.money(value)
    value = value.to_s.strip
    return nil if value.empty?
    value.match?(/\A\d+(\.\d{1,2})?\z/) ? "$#{value}" : value
  end

  # How long it has waited for an answer: until it was decided, or until now.
  def waiting_for
    (decided_at || Time.current) - submitted_at
  end

  def waiting_days = (waiting_for / 1.day).floor

  # "today", "1 day", "4 days"
  def waiting_text
    waiting_days.zero? ? "today" : "#{waiting_days} #{'day'.pluralize(waiting_days)}"
  end

  def overdue? = open? && submitted_at < ESCALATE_AFTER.ago

  def status_label
    case status
    when "submitted" then "Waiting for a reviewer"
    when "in_review" then "Being reviewed"
    when "approved" then on_calendar? ? "On the calendar" : "Approved"
    when "declined" then "Not this time"
    when "withdrawn" then "Withdrawn"
    end
  end

  def status_tone
    { "submitted" => :warn, "in_review" => :info, "approved" => :ok, "declined" => :err }[status]
  end

  def class? = event_type == "class"

  def event_type_label = EVENT_TYPES.fetch(event_type, EVENT_TYPES["other"]).first

  # The checklist lines that fit this request: the class lines for a class,
  # the money line only when it costs something.
  def checklist_items
    CHECKLIST.select do |key, _label|
      case key
      when "about" then !class?
      when "money" then paid? && !class?
      when "split" then paid? && class?
      when *CLASS_ONLY then class?
      else true
      end
    end
  end

  def checklist_done
    checklist_items.keys.count { |key| checklist.dig(key, "by").present? }
  end

  # Other things on the lab's day: the public calendar's events that day, and
  # other requests for the same day that are still open or approved.
  def same_day_events
    return [] unless starts_on
    LabCalendar.between(starts_on..starts_on)
  rescue LabCalendar::Unavailable, StandardError => e
    Rails.logger.warn("event request #{id}: calendar unavailable: #{e.class}: #{e.message}")
    nil
  end

  def same_day_requests
    return EventRequest.none unless starts_on
    EventRequest.where(starts_on: starts_on, status: OPEN + ["approved"]).where.not(id: id).oldest_first
  end

  def overlaps?(other_start, other_end)
    starts_at && ends_at && other_start && other_end && other_start < ends_at && other_end > starts_at
  end

  # Writes a line to the request's history. actor is a User, or a string for
  # the person who asked (who may have no account).
  def log!(kind, actor, body = nil)
    user = actor.is_a?(User) ? actor : nil
    name = user ? user.name : actor.to_s.presence || contact_name
    activities.create!(kind: kind, user: user, actor_name: name, body: body.presence)
  end

  # The unsaved changes, one per line, for the request's history.
  def change_summary
    drop_class_answers # so a dropped answer is listed too
    changes.except("updated_at", "checklist").map do |field, (before, after)|
      "#{self.class.human_attribute_name(field)}: #{show_value(before, field)} -> #{show_value(after, field)}"
    end.join("\n")
  end

  private

  def cost_label(value)
    return nil if value.blank?
    self.class.free_cost?(value) ? "Free" : self.class.money(value)
  end

  def show_value(value, field = nil)
    return EVENT_TYPES.fetch(value, [value]).first if field == "event_type" && value
    return (value == "other" ? "Something else" : REPEATS.fetch(value, value)) if field == "repeats" && value
    case value
    when nil, "" then "(blank)"
    when true then "yes"
    when false then "no"
    when BigDecimal then value.to_s("F").sub(/\.0\z/, "")
    else value.to_s.truncate(300)
    end
  end

  # Class answers given before the kind was changed are dropped, so a meetup
  # never goes on the calendar as certifying anyone. (Kept while no kind is
  # chosen, so a form sent back for that keeps them.)
  def drop_class_answers
    self.certifies_on = self.prerequisites = nil if event_type.present? && !class?
  end

  def starts_in_the_future
    errors.add(:starts_on, "is in the past") if starts_on && starts_on < Time.zone.today
  end

  def repeat_until_after_start
    errors.add(:repeat_until, "is before the first date") if repeat_until && starts_on && repeat_until < starts_on
  end
end
