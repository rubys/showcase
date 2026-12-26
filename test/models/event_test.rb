require "test_helper"

class EventTest < ActiveSupport::TestCase
  setup do
    @event = events(:one)
    Event.current = @event
  end

  # ===== SCORING STYLE RESOLUTION =====

  test "first day of the event" do
    {
      '2025-03-07' => '2025-03-07',
      '2025-03-07 - 2025-03-09' => '2025-03-07',
      '1/11/25' => '2025-01-11',
      '3/15/25' => '2025-03-15',
      '23/11/2025' => '2025-11-23',
      '08.12.2024' => '2024-12-08',
      'June 23 & 24, 2023' => '2023-06-23',
      'Saturday, December 16th, 2023' => '2023-12-16',
      'August 22nd' => nil,
      'June 21-24' => nil,
      '' => nil,
      nil => nil
    }.each do |date, day|
      assert_equal [date, day], [date, Event.new(date: date).first_day&.iso8601]
    end
  end

  test "each heat category resolves to its own scoring style" do
    @event.assign_attributes(open_scoring: '1', closed_scoring: 'G',
      multi_scoring: '#', solo_scoring: '4', heat_range_cat: 0)

    assert_equal '1', @event.scoring_for('Open')
    assert_equal 'G', @event.scoring_for('Closed')
    assert_equal '#', @event.scoring_for('Multi')
    assert_equal '4', @event.scoring_for('Solo')
  end

  test "closed heats follow the open style when set to same as open" do
    @event.assign_attributes(open_scoring: '&', closed_scoring: '=', heat_range_cat: 0)

    assert @event.closed_follows_open?
    assert_equal '&', @event.scoring_for('Closed')
  end

  test "closed heats follow the open style when combined with open" do
    @event.assign_attributes(open_scoring: '&', closed_scoring: 'G', heat_range_cat: 1)

    assert @event.closed_follows_open?
    assert_equal '&', @event.scoring_for('Closed')
  end

  test "closed heats keep their own style when scored separately" do
    @event.assign_attributes(open_scoring: '1', closed_scoring: '&', heat_range_cat: 0)

    assert_not @event.closed_follows_open?
    assert_equal '1', @event.scoring_for('Open')
    assert_equal '&', @event.scoring_for('Closed')
  end

  test "feedback styles are recognized per category" do
    @event.assign_attributes(open_scoring: '1', closed_scoring: '&', heat_range_cat: 0)

    assert_not @event.feedback_scoring?('Open')
    assert @event.feedback_scoring?('Closed')
    assert @event.any_feedback_scoring?
  end

  test "no feedback when neither category uses a feedback style" do
    @event.assign_attributes(open_scoring: '1', closed_scoring: 'G', heat_range_cat: 0)

    assert_not @event.any_feedback_scoring?
  end

  test "all three feedback styles collect feedback" do
    %w(+ & @).each do |style|
      @event.assign_attributes(open_scoring: style, closed_scoring: '=')
      assert @event.feedback_scoring?('Open'), "expected #{style} to collect feedback"
    end
  end

  # ===== PARTNERLESS ENTRIES TESTS =====

  test "should create Nobody person when partnerless_entries is enabled" do
    # Ensure Nobody doesn't exist initially
    Person.find_by(id: 0)&.destroy

    # Create a level if none exist
    unless Level.any?
      Level.create!(id: 1, name: 'Test Level')
    end

    @event.update!(partnerless_entries: true)

    assert Person.exists?(0), "Nobody person should be created"
    nobody = Person.find(0)
    assert_equal 'Nobody', nobody.name
    assert_equal 'Student', nobody.type
    assert_equal 0, nobody.back
    assert_not_nil nobody.studio
    assert_not_nil nobody.level
  end

  test "should not create Nobody person when partnerless_entries is disabled" do
    # Ensure Nobody doesn't exist initially
    Person.find_by(id: 0)&.destroy

    @event.update!(partnerless_entries: false)

    assert_not Person.exists?(0), "Nobody person should not be created when feature is disabled"
  end

  test "should not create duplicate Nobody person if it already exists" do
    # Create Nobody manually
    unless Level.any?
      Level.create!(id: 1, name: 'Test Level')
    end

    event_staff = Studio.find_or_create_by(name: 'Event Staff') { |s| s.tables = 0 }
    Person.create!(
      id: 0,
      name: 'Nobody',
      type: 'Student',
      studio: event_staff,
      level: Level.first,
      back: 0
    )

    initial_count = Person.where(id: 0).count
    assert_equal 1, initial_count

    # Enable partnerless entries
    @event.update!(partnerless_entries: false)
    @event.update!(partnerless_entries: true)

    # Should still only have one Nobody
    final_count = Person.where(id: 0).count
    assert_equal 1, final_count
  end

  test "should create Event Staff studio if it doesn't exist" do
    # Remove Event Staff studio if it exists
    Studio.find_by(name: 'Event Staff')&.destroy

    # Ensure Nobody doesn't exist
    Person.find_by(id: 0)&.destroy

    # Create a level if none exist
    unless Level.any?
      Level.create!(id: 1, name: 'Test Level')
    end

    @event.update!(partnerless_entries: true)

    event_staff = Studio.find_by(name: 'Event Staff')
    assert_not_nil event_staff, "Event Staff studio should be created"
    assert_equal 0, event_staff.tables

    nobody = Person.find(0)
    assert_equal event_staff, nobody.studio
  end

  test "should only trigger on change from false to true" do
    # Ensure Nobody doesn't exist initially
    Person.find_by(id: 0)&.destroy

    # Create a level if none exist
    unless Level.any?
      Level.create!(id: 1, name: 'Test Level')
    end

    # Set to true initially
    @event.update!(partnerless_entries: true)
    assert Person.exists?(0), "Nobody should be created on first enable"

    # Delete Nobody
    Person.find(0).destroy

    # Update event with partnerless_entries still true (no change)
    @event.update!(name: 'Changed Name')
    assert_not Person.exists?(0), "Nobody should not be recreated when setting doesn't change"

    # Now disable and re-enable
    @event.update!(partnerless_entries: false)
    assert_not Person.exists?(0)

    @event.update!(partnerless_entries: true)
    assert Person.exists?(0), "Nobody should be created when changed from false to true"
  end
end
