# Event requests: anyone can propose an event on a public form, the lab's
# event reviewers work through them in a queue, and every step is kept in
# event_request_activities. See docs/event-requests.md.
class CreateEventRequests < ActiveRecord::Migration[7.2]
  def change
    create_table :event_requests do |t|
      # A random token for the status link sent to whoever asked.
      t.string :public_token, null: false

      # Who is asking (from the form; no account needed)
      t.string :contact_name, null: false
      t.string :contact_email, null: false
      t.string :contact_phone
      t.references :user # set when they were signed in

      # The event, in the same questions as the old Google Form
      t.string :title, null: false
      # class, meetup, social, talk or other (EventRequest::EVENT_TYPES)
      t.string :event_type, null: false, default: "other"
      t.date :starts_on, null: false
      t.string :start_time, null: false # "19:00", lab time
      t.decimal :duration_hours, precision: 4, scale: 2, null: false
      t.boolean :host_needed, null: false, default: false
      t.string :cost_nonmember
      t.string :cost_member
      t.string :minimum_age
      t.integer :max_participants
      t.text :description, null: false
      t.text :other_info
      t.text :needs_from_lab
      t.boolean :dates_flexible, null: false, default: false

      # Added to the old form
      t.string :repeats, null: false, default: "once"
      t.date :repeat_until
      t.string :repeat_notes
      t.string :registration_url
      t.string :certifies_on
      t.string :prerequisites

      # The review. submitted_at is when it was sent, or sent again after a
      # "not this time" or a withdrawal; the 3-day clock runs from it.
      t.string :status, null: false, default: "submitted"
      t.datetime :submitted_at, null: false, default: -> { "CURRENT_TIMESTAMP" }
      t.references :reviewer # who took it
      t.datetime :taken_at
      t.references :decided_by
      t.datetime :decided_at
      t.jsonb :checklist, null: false, default: {}

      # On the calendar
      t.string :google_event_id
      t.string :google_event_url
      t.datetime :published_at
      t.references :published_by

      # Nothing gets lost: when events@ was told, and when the backup was.
      t.datetime :alerted_at
      t.datetime :escalated_at
      t.string :submitted_ip

      t.timestamps
    end
    add_index :event_requests, :public_token, unique: true
    add_index :event_requests, [:status, :created_at]
    add_index :event_requests, :starts_on

    create_table :event_request_activities do |t|
      t.references :event_request, null: false
      t.references :user
      t.string :actor_name, null: false
      t.string :kind, null: false
      t.text :body
      t.datetime :created_at, null: false
    end

    add_column :users, :events_reviewer, :boolean, null: false, default: false
  end
end
