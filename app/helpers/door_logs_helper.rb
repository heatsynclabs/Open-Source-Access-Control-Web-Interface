module DoorLogsHelper
  PREFIX_SOURCES = {
    'api_rem_' => 'Mobile App',
    'rem_'     => 'Web'
  }.freeze

  ACTIONS = {
    'l' => 'locked',
    'o' => 'open',
    'u' => 'unlocked'
  }.freeze

  # Remote commands carry the member's id as data; this id is the after-hours lock.
  AUTOMATIC_LOCK_ID = 468
  # The board logs a card number as two values, the high part times this plus the low part.
  CARD_HALF = 32767

  DOORS = { 1 => "front door", 2 => "rear door" }.freeze

  # What each remote command did, by the part of its key after rem_ or api_rem_
  # (DoorLog.parse_command's url_param). The rear unlock is logged, then refused.
  REMOTE_ACTIONS = {
    "o1" => "Opened the front door",
    "o2" => "Opened the rear door",
    "u" => "Unlocked both doors",
    "u=1" => "Unlocked the front door",
    "u=2" => "Asked to unlock the rear door (refused)",
    "l" => "Locked both doors",
    "l=1" => "Locked the front door",
    "l=2" => "Locked the rear door",
    "2" => "Armed the alarm",
    "1" => "Disarmed the alarm",
    "9" => "Sent a command the door does not know"
  }.freeze

  # The board logs a card or PIN pad value as an upper-case row (the low part)
  # followed by a lower-case one (the high part), in the same import.
  PAIRED_HALVES = { "g" => "G", "d" => "D", "r" => "R", "c" => "C" }.freeze
  # PIN pad commands the firmware acts on after a granted swipe.
  PIN_COMMANDS = {
    1 => "disarm the alarm",
    2 => "arm the alarm and lock up",
    3 => "lock the front door, unlock the rear",
    4 => "keep both doors unlocked"
  }.freeze
  ALARM_MODES = { 0 => "off", 1 => "armed", 4 => "door chime" }.freeze
  ALARM_STATES = { 0 => "not sounding", 1 => "siren on", 2 => "countdown, strobe on" }.freeze
  BOARD_REFUSALS = { 0 => "wrong password", 1 => "too many tries", 2 => "not logged in" }.freeze

  # One row of the door log as people read it.
  #   meaning  what happened, in words
  #   tone     row tint: tone-ok, tone-err, tone-info, tone-quiet or nil
  #   user     the member it is about, when known (linked to their door activity)
  #   who      text for the Who column when there is no member (a card nobody holds)
  #   raw      the board's own key and value, both halves for a card
  #   folded   a second half shown in the row before it; not drawn on its own
  DoorLogLine = Struct.new(:log, :meaning, :tone, :icon, :user, :who, :raw, :folded, keyword_init: true)

  # Every row of the page, worked out at once: cards and names are looked up
  # in one query each instead of one or two per row. door_logs come newest
  # first; the page keeps imports newest first but shows the rows inside one
  # import in the order they happened, so a swipe reads top to bottom: the
  # card, the door unlocking, the PIN pad, the door locking again.
  def door_log_lines(door_logs)
    logs = in_board_order(door_logs.to_a)
    highs = paired_highs(logs)
    numbers = logs.each_with_object({}) do |log, found|
      next unless %w[G D R].include?(log.key) && highs.key?(log.id)
      found[log.id] = (highs[log.id] * CARD_HALF + log.data.to_i).to_s(16)
    end
    cards = Card.where("lower(card_number) IN (?)", numbers.values.map(&:downcase).uniq).includes(:user)
      .index_by { |card| card.card_number.downcase.sub(/\A0+/, "") }
    members = User.where(id: remote_member_ids(logs)).index_by(&:id)
    folded = highs[:folded]

    logs.map do |log|
      next DoorLogLine.new(log: log, raw: raw_value(log), folded: true) if folded.include?(log.id)
      if numbers[log.id]
        describe_card(log, numbers[log.id], cards[numbers[log.id].sub(/\A0+/, "")]&.user, highs[log.id])
      elsif log.key == "C" && highs.key?(log.id)
        describe_pin_pad(log, highs[log.id])
      elsif remote_command?(log)
        describe_remote(log, members)
      else
        describe_board(log)
      end
    end
  end

  # A member's name linking to their door activity on this page.
  def door_member_link(user, type: nil)
    link_to user.name.presence || "Member #{user.id}", door_logs_path(user_id: user.id, type: (type unless type == "all")),
            title: "Door activity for #{user.name}"
  end

  # A Lucide icon name for where a remote command came from.
  def access_source_icon(source)
    source == PREFIX_SOURCES['api_rem_'] ? "smartphone" : "monitor"
  end

  # [source, action] for a remote command key like "api_rem_o1", or nils.
  def extract_access_info(door_log)
    key_base = door_log.key.split('=').first  # remove trailing "=1"
    prefix = PREFIX_SOURCES.keys.find { |p| key_base.start_with?(p) }
    action = prefix && ACTIONS[key_base[prefix.length]]
    action ? [PREFIX_SOURCES[prefix], action] : [nil, nil]
  end

  private

  # Rows saved within a second of each other came in one import (or one
  # status report); turn each such run from newest-first to oldest-first.
  def in_board_order(logs)
    logs.chunk_while { |newer, older| (newer.created_at - older.created_at).abs < 1 }
        .flat_map { |batch| batch.sort_by { |log| [log.created_at, log.id] } }
  end

  # { upper-case row id => its high half } for each upper-case card or PIN pad
  # row followed by its lower-case half (same import), plus :folded => the
  # ids of those lower-case rows.
  def paired_highs(logs)
    highs = { folded: Set.new }
    logs.each_cons(2) do |upper, lower|
      next unless PAIRED_HALVES[lower.key] == upper.key
      next unless (lower.created_at - upper.created_at).abs <= 2
      next if highs.key?(upper.id)
      highs[upper.id] = lower.data.to_i
      highs[:folded] << lower.id
    end
    highs
  end

  def raw_value(log)
    "#{log.key} #{log.data}"
  end

  def raw_pair(log, high)
    "#{log.key} #{log.data} · #{log.key.downcase} #{high}"
  end

  def describe_card(log, number, holder, high)
    meaning, tone = case log.key
                    when "G" then ["Card #{number} let in", "tone-ok"]
                    when "D" then ["Card #{number} turned away", "tone-err"]
                    else ["Card #{number} read", nil]
                    end
    DoorLogLine.new(log: log, meaning: meaning, tone: tone, user: holder, who: ("Card not on file" unless holder),
                    raw: raw_pair(log, high))
  end

  def describe_pin_pad(log, high)
    value = high * CARD_HALF + log.data.to_i
    if value.zero?
      DoorLogLine.new(log: log, meaning: "PIN pad: nothing typed after the swipe", tone: "tone-quiet", raw: raw_pair(log, high))
    else
      command = PIN_COMMANDS[value]
      meaning = command ? "PIN pad command #{value}: #{command}" : "PIN pad: #{value.to_s(16)} typed (not a command)"
      DoorLogLine.new(log: log, meaning: meaning, raw: raw_pair(log, high))
    end
  end

  def remote_command?(log)
    log.key.start_with?("rem_", "api_rem_") && log.data.to_s.match?(/\A\d+\z/)
  end

  def remote_member_ids(logs)
    logs.select { |log| remote_command?(log) }.map { |log| log.data.to_i }.uniq - [AUTOMATIC_LOCK_ID]
  end

  def describe_remote(log, members)
    phone = log.key.start_with?("api_rem_")
    command = log.key.delete_prefix(phone ? "api_rem_" : "rem_")
    action = REMOTE_ACTIONS[command] || "Sent \"#{command}\""
    if log.data.to_i == AUTOMATIC_LOCK_ID
      return DoorLogLine.new(log: log, meaning: "#{action} (night lock)", tone: "tone-quiet", icon: "clock", who: "Night lock",
                             raw: raw_value(log))
    end
    member = members[log.data.to_i]
    DoorLogLine.new(log: log, meaning: "#{action} from the #{phone ? 'phone app' : 'website'}",
                    tone: (command == "u=2" ? "tone-err" : "tone-info"), icon: (phone ? "smartphone" : "monitor"),
                    user: member, who: ("Member #{log.data} (removed)" unless member), raw: raw_value(log))
  end

  # Rows the board writes about itself: doors, status reports, the alarm and
  # its own housekeeping.
  def describe_board(log)
    value = log.data.to_i
    door = DOORS[value]
    meaning, tone = case log.key
      when "U" then [door ? "#{door.capitalize} unlocked" : "Door unlocked (#{value})", nil]
      when "L" then [door ? "#{door.capitalize} locked" : "Doors locked (#{value})", nil]
      when "door_1_locked", "door_2_locked"
        name = log.key == "door_1_locked" ? "Front door" : "Rear door"
        ["#{name} reports #{value == 1 ? 'locked' : 'unlocked'}", "tone-quiet"]
      when "armed" then ["Alarm mode: #{ALARM_MODES.fetch(value, "unknown (#{value})")}", "tone-quiet"]
      when "activated" then ["Alarm: #{ALARM_STATES.fetch(value, "unknown (#{value})")}", value.zero? ? "tone-quiet" : "tone-err"]
      when "alarm_2", "alarm_3"
        ["Alarm zone #{log.key[-1]} sensor reads #{value == 1 ? 'tripped' : 'normal'}", "tone-quiet"]
      when "F" then ["Board refused a command: #{BOARD_REFUSALS.fetch(value, "reason #{value}")}", "tone-quiet"]
      when "a" then ["Card added to slot #{value}", nil]
      when "d" then ["Card deleted from slot #{value}", nil]
      when "i" then ["Could not add a card to slot #{value}", "tone-err"]
      when "I" then ["Could not delete slot #{value}", "tone-err"]
      when "c" then ["Board checked card slot #{value}", "tone-quiet"]
      when "Z" then ["Every card cleared from the board", "tone-err"]
      when "z" then ["Board log cleared", "tone-quiet"]
      when "S" then ["Signed in to the board", "tone-quiet"]
      when "Q" then ["Superuser card #{value} used", nil]
      when "T" then ["Alarm went off", "tone-err"]
      when "t" then ["Alarm sensor reading re-learned (#{value})", nil]
      when "A" then ["Alarm mode set: #{ALARM_MODES.fetch(value, "level #{value}")}", nil]
      when "m" then ["Alarm state: #{ALARM_STATES.fetch(value, "level #{value}")}", nil]
      when "s" then ["Alarm zone #{value} tripped", nil]
      when "H", "M", "E" then ["Board clock: #{{ 'H' => 'hour', 'M' => 'minute', 'E' => 'second' }[log.key]} #{value}", "tone-quiet"]
      when "g", "r" then ["Second half of a card number (first half missing)", "tone-quiet"]
      when "G", "D", "R" then ["Card event, second half missing (#{value})", nil]
      when "C" then ["PIN pad value, second half missing (#{value})", "tone-quiet"]
      else ["Not a known entry", "tone-quiet"]
    end
    DoorLogLine.new(log: log, meaning: meaning, tone: tone, raw: raw_value(log))
  end
end
