# One line in an event request's history. Never edited; the request page and
# the status page read them in order.
class EventRequestActivity < ActiveRecord::Base
  belongs_to :event_request
  belongs_to :user, optional: true

  # Kinds the person who asked sees on their status page. Notes are for
  # reviewers only, and so is the checklist.
  PUBLIC_KINDS = %w[submitted edited resubmitted changed taken message reply approved declined published withdrawn reopened].freeze

  KINDS = (PUBLIC_KINDS + %w[note released checklist alert_failed escalated]).freeze

  validates :kind, inclusion: { in: KINDS }
  validates :actor_name, presence: true

  scope :public_lines, -> { where(kind: PUBLIC_KINDS) }

  def readonly? = persisted?

  # What happened, in words, for either page. Reviewers see names; the person
  # who asked sees "a reviewer" (show_names: false), never a member's name.
  def summary(show_names: true)
    who = show_names ? actor_name : "A reviewer"
    case kind
    when "submitted" then "#{actor_name} sent the request"
    when "edited" then "#{actor_name} changed the request"
    when "resubmitted" then "#{actor_name} sent it again"
    when "taken" then "#{who} is looking at it"
    when "released" then "#{who} put it back in the queue"
    when "message" then "#{who} wrote"
    when "reply" then "#{actor_name} replied"
    when "note" then "#{actor_name} left a note (reviewers only)"
    when "checklist" then "#{actor_name} updated the checklist"
    when "changed" then "#{who} edited the details"
    when "approved" then "#{who} approved it"
    when "declined" then "#{who} said not this time"
    when "published" then "#{who} put it on the calendar"
    when "withdrawn" then "#{actor_name} withdrew it"
    when "reopened" then "#{who} reopened it"
    when "alert_failed" then "The email to events@ did not go; the daily check sends it again"
    when "escalated" then "Open for 3 days: sent to the backup"
    else kind.humanize
    end
  end
end
