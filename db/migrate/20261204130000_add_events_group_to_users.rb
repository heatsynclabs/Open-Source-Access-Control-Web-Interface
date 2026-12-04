# The address the site put in the events@ Google Group for an event reviewer
# (EventReviewerGroup), and a note when it could not.
class AddEventsGroupToUsers < ActiveRecord::Migration[7.2]
  def change
    add_column :users, :events_group_email, :string
    add_column :users, :events_group_note, :string
  end
end
