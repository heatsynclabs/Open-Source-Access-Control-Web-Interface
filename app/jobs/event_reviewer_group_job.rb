# Puts a reviewer in the events@ group, or takes them out, after their role
# or email changes (EventReviewerGroup). With a user id it syncs that user;
# with an email only, the user was deleted and the address comes out.
class EventReviewerGroupJob < ActiveJob::Base
  def perform(user_id, gone_email = nil)
    if (user = User.find_by(id: user_id))
      EventReviewerGroup.sync(user)
    else
      EventReviewerGroup.forget(gone_email)
    end
  end
end
