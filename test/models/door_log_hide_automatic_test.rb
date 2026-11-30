require "test_helper"

class DoorLogHideAutomaticTest < ActiveSupport::TestCase
  AUTO = DoorLogsHelper::AUTOMATIC_LOCK_ID
  T = Time.zone.local(2026, 11, 29, 22, 0)

  setup { DoorLog.delete_all }

  def log(key, data, at)
    DoorLog.create!(key: key, data: data, created_at: at, updated_at: at)
  end

  def kept
    DoorLog.without_automatic_locking.order(:created_at, :id).pluck(:key, :data)
  end

  test "drops the night lock, its board rows and the status reports" do
    log("rem_l", AUTO, T)
    log("door_1_locked", 1, T + 2.seconds)
    log("door_2_locked", 1, T + 2.seconds)
    log("F", 2, T + 120.seconds)
    log("L", 1, T + 120.seconds)
    log("L", 2, T + 120.seconds)

    assert_empty kept
  end

  test "keeps a card swipe with its unlock and relock from the same import" do
    at = T + 10.minutes
    log("G", 6195, at)
    log("g", 197, at)
    log("U", 2, at)
    log("C", 0, at)
    log("c", 0, at)
    log("L", 2, at)
    log("door_2_locked", 1, at + 1.second)

    assert_equal [["G", 6195], ["g", 197], ["U", 2], ["C", 0], ["c", 0], ["L", 2]], kept
  end

  test "keeps members' remote commands and denied cards" do
    log("rem_u=1", 42, T)
    log("api_rem_l=1", 42, T + 1.minute)
    log("d", 3, T + 2.minutes)
    log("D", 77, T + 2.minutes)

    assert_equal [["rem_u=1", 42], ["api_rem_l=1", 42], ["d", 3], ["D", 77]], kept
  end

  test "keeps a remote command with no member id" do
    log("rem_l", nil, T)

    assert_equal [["rem_l", nil]], kept
  end

  test "board lock rows more than a second from a swipe are dropped" do
    log("G", 6195, T)
    log("L", 1, T + 2.seconds)

    assert_equal [["G", 6195]], kept
  end
end
