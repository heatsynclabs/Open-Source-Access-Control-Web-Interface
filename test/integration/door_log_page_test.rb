require "test_helper"

# The admin door log: every row in words, names that open one member's door
# activity, and that view's exact matching of a member's own rows.
class DoorLogPageTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  T = Time.zone.local(2026, 11, 29, 18, 0)
  AUTO = DoorLogsHelper::AUTOMATIC_LOCK_ID

  setup do
    DoorLog.delete_all
    Rails.cache.clear
    @admin = member("Ada Admin", admin: true)
    @eric = member("Eric Example", card: "62976e")       # g 197, G 6195
    @robin = member("Robin Example", card: "25ed31d")    # g 1213, G 22490
  end

  def member(name, admin: false, card: nil)
    user = User.new(name: name, email: "#{SecureRandom.hex(6)}@example.invalid", password: "password", admin: admin,
                    orientation: Date.current - 30, postal_code: "85201", current_skills: "x", desired_skills: "x",
                    marketing_source: "x")
    user.define_singleton_method(:send_new_user_email) {}
    user.save!
    Card.create!(user: user, card_number: card, card_permissions: 1) if card
    user
  end

  def log(key, data, at)
    DoorLog.create!(key: key, data: data, created_at: at, updated_at: at)
  end

  # A swipe as the board writes it: G, g, U, C, c, L in one import.
  def swipe(low, high, at, door: 2)
    log("G", low, at)
    log("g", high, at + 0.002)
    log("U", door, at + 0.003)
    log("C", 0, at + 0.004)
    log("c", 0, at + 0.005)
    log("L", door, at + 0.006)
  end

  test "rows are in words, card halves fold into one row, names link to their activity" do
    swipe(6195, 197, T)
    log("rem_u=1", @robin.id, T + 1.minute)
    log("rem_l", AUTO, T + 2.minutes)
    log("F", 2, T + 3.minutes)
    log("door_1_locked", 1, T + 4.minutes)
    log("a", 12, T + 5.minutes)
    sign_in @admin

    get door_logs_path
    assert_response :success
    body = response.body
    assert_includes body, "Card 62976e let in"
    assert_includes body, "PIN pad: nothing typed after the swipe"
    assert_includes body, "Rear door unlocked"
    assert_includes body, "Rear door locked"
    assert_includes body, "Unlocked the front door from the website"
    assert_includes body, "Locked both doors (night lock)"
    assert_includes body, "Board refused a command: not logged in"
    assert_includes body, "Front door reports locked"
    assert_includes body, "Card added to slot 12"
    assert_includes body, "G 6195 · g 197"
    assert_select "a[href=?]", door_logs_path(user_id: @eric.id), text: "Eric Example"
    assert_select "a[href=?]", door_logs_path(user_id: @robin.id), text: "Robin Example"
    # Inside one import the rows read in the order they happened.
    meanings = css_select("table.door-log tbody tr td:nth-child(2)").map { |td| td.text.strip }
    assert_equal ["Card 62976e let in", "Rear door unlocked", "PIN pad: nothing typed after the swipe", "Rear door locked"],
                 meanings.last(4)
    # The g and c halves are folded into the rows before them, not drawn alone.
    assert_select "table.door-log tbody tr", 9 # 11 rows, 2 halves folded
  end

  test "a member's view has only their swipes and commands, matched on both card halves" do
    swipe(6195, 197, T)                  # Eric's card
    swipe(6195, 999, T + 10.minutes)     # same low half, another card: not Eric's
    swipe(22490, 1213, T + 20.minutes)   # Robin
    log("rem_o2", @eric.id, T + 30.minutes)
    log("rem_o2", @robin.id, T + 31.minutes)
    log("rem_l", AUTO, T + 40.minutes)

    found = DoorLog.for_member(@eric).order(:created_at).pluck(:key, :data)
    assert_equal [["G", 6195], ["g", 197], ["rem_o2", @eric.id]], found

    sign_in @admin
    get door_logs_path(user_id: @eric.id)
    assert_response :success
    assert_includes response.body, "Door activity for"
    assert_includes response.body, "Opened the rear door from the website"
    assert_not_includes response.body, "Robin Example"
    assert_select "table.door-log th", text: "Who", count: 0
    assert_not_includes response.body, "Card 18737cb" # 999 * 32767 + 6195, the other card
    assert_select "a[href=?]", door_logs_path, text: /Show everyone/
    assert_select "table.door-log tbody tr", 2
  end

  test "a member with no activity gets an empty view, not an error" do
    sign_in @admin
    get door_logs_path(user_id: @robin.id)
    assert_response :success
    assert_includes response.body, "No door activity found for Robin Example."
  end

  test "members who are not admins cannot open the door log" do
    sign_in @eric
    get door_logs_path(user_id: @robin.id)
    assert_not_equal 200, response.status
  end
end
