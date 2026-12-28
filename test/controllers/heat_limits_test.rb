require 'test_helper'

# The pages that say who has more heats of a dance than the limit.
class HeatLimitsTest < ActionDispatch::IntegrationTest
  setup do
    @event = events(:one)
    @event.update!(heat_range_cat: 0, include_open: true, include_closed: true, dance_limit: 1)
    Event.current = @event
    @dance = Dance.create!(name: 'Limits Waltz', order: 960)
    # Later categories first, so that the order isn't the one they were added in
    20.times do |i|
      name = format('Limits %02d', i)
      back = (Person.maximum(:back) || 0) + 1
      lead = Person.create!(name: "Teacher, #{name}", studio: studios(:one), type: 'Professional', role: 'Leader', back: back)
      follow = Person.create!(name: "Student, #{name}", studio: studios(:one), type: 'Student', role: 'Follower', level: levels(:one), age: ages(:one))
      entry = Entry.create!(lead: lead, follow: follow, age: ages(:one), level: levels(:one))
      %w[Open Closed].each { |category| 2.times { |n| Heat.create!(entry: entry, dance: @dance, category: category, number: i * 4 + n + 1) } }
    end
  end

  test "equals are listed in order" do
    get limits_heats_url
    rows = css_select('tbody tr').map { |row| row.css('td').first(3).map { |cell| cell.text.strip } }.select { |row| row[1] == @dance.name }
    assert_equal 80, rows.length
    assert_equal rows.sort_by { |name, _, category| [name, category] }, rows

    get heats_dance_url(@dance)
    rows = css_select('tbody tr').map { |row| row.css('td')[1, 2].map { |cell| cell.text.strip } }
    assert_equal 80, rows.length
    assert_equal rows.sort, rows
  end

  test "says what the limit is if only some dances have one" do
    @event.update!(dance_limit: nil)
    @dance.update!(limit: 1)
    get limits_heats_url
    assert_select 'ul.info-box li', 'Some dances have custom limits that override the default of ∞ heats'
  end
end
