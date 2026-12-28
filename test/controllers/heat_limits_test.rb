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

  # Someone who does both: this many as leader, and as follower
  def both(leads, follows, type: 'Student')
    count = Person.count
    people = %w[Leader Follower Both].map do |role|
      kind = role == 'Both' ? type : (%w[Student Professional] - [type]).first
      back = kind == 'Professional' || role == 'Both' ? (Person.maximum(:back) || 0) + 1 : nil
      Person.create!(name: "Does #{role}, Limits #{count}", studio: studios(:one), type: kind, role: role, back: back, level: levels(:one), age: ages(:one))
    end
    @entries = [{ lead: people[2], follow: people[1] }, { lead: people[0], follow: people[2] }].zip([leads, follows]).map do |pair, heats|
      entry = Entry.create!(pair.merge(age: ages(:one), level: levels(:one)))
      heats.times { |i| Heat.create!(entry: entry, dance: @dance, category: 'Open', number: 0) }
      entry
    end
    people[2]
  end

  # Save an entry's form with this many heats of the dance
  def save_entry(entry, person, open: nil, closed: nil)
    Event.current = nil
    heats = { Open: open, Closed: closed }.compact.transform_values { |count| { @dance.id => count } }
    patch entry_url(entry), params: { entry: { primary: person.id, partner: entry.partner(person).id, role: person == entry.lead ? 'Leader' : 'Follower',
      age: entry.age_id, level: entry.level_id, entries: heats } }
    response.status
  end

  def listed(url = limits_heats_url)
    Event.current = nil
    get url
    css_select('tbody tr.bg-red-50').map { |row| row.css('td a').first.text }.uniq
  end

  test "equals are listed in order" do
    get limits_heats_url
    rows = css_select('tbody tr').map { |row| row.css('td').first(3).map { |cell| cell.text.strip } }.select { |row| row[1] == @dance.name }
    assert_equal 40, rows.length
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

  test "heats as leader and as follower count together" do
    @event.update!(dance_limit: 4)
    person = both(2, 1)
    assert_equal 302, save_entry(@entries.last, person, open: 2)
    assert_equal 422, save_entry(@entries.last, person, open: 3)
    assert_not_includes listed, person.name
  end

  test "professionals are only limited if a dance has a limit of its own" do
    teacher, student = both(2, 2, type: 'Professional'), both(2, 2)
    pages = [limits_heats_url, heats_dance_url(@dance)]
    pages.each do |url|
      names = listed(url)
      assert_includes names, student.name
      assert_not_includes names, teacher.name
      assert_select 'ul.info-box li', 'Only students have a limit'
    end
    @dance.update!(limit: 3)
    pages.each { |url| assert_includes listed(url), teacher.name }
    assert_select 'ul.info-box li', text: 'Only students have a limit', count: 0
  end

  test "an entry's own heats count" do
    @event.update!(dance_limit: 3)
    person = both(3, 0)
    entry = @entries.first
    assert_equal 422, save_entry(entry, person, open: 4)
    assert_equal 302, save_entry(entry, person, closed: 3)
    # Those from before the limit can stay, or be fewer
    @event.update!(dance_limit: 1)
    assert_equal 302, save_entry(entry, person, open: 3)
    assert_equal 302, save_entry(entry, person, open: 2)
  end

  test "open and closed heats count together where they're danced together" do
    @event.update!(dance_limit: 3, heat_range_cat: 1)
    person = both(1, 0)
    assert_equal 422, save_entry(@entries.first, person, open: 2, closed: 2)
    assert_equal 422, save_entry(@entries.first, person, closed: 3)
    assert_equal 302, save_entry(@entries.first, person, open: 0, closed: 3)
  end

  test "heats that are added to an entry count with those it has" do
    @event.update!(dance_limit: 3)
    person = both(2, 0)
    add = ->(count) { Event.current = nil; post entries_url, params: { entry: { primary: person.id, partner: @entries.first.follow_id, role: 'Leader', age: ages(:one).id, level: levels(:one).id, entries: { Open: { @dance.id => count } } } }; response.status }
    assert_equal 422, add.(2)
    assert_equal 302, add.(1)
  end

  test "what's refused for a couple who have an entry shows that entry, and saves nothing" do
    @event.update!(dance_limit: 3)
    person = both(2, 0)
    # First in the menu of partners
    Person.create!(name: 'Aaa, Limits', studio: studios(:one), type: 'Professional', role: 'Follower', back: Person.maximum(:back) + 1)
    entry, other = @entries.first, Dance.order(:id).first
    Event.current = nil
    assert_no_difference 'Heat.count' do
      post entries_url, params: { entry: { primary: person.id, partner: entry.follow_id, role: 'Leader', age: ages(:one).id, level: levels(:one).id, entries: { Open: { other.id => 1, @dance.id => 2 } } } }
    end
    assert_response :unprocessable_content
    assert_select "form#entry-form[action='#{entry_path(entry)}']"
    assert_select 'select[name="entry[partner]"] option[selected]', entry.follow.display_name
    # What there would be, to be put right
    assert_select %(input[name="entry[entries][Open][#{@dance.id}]"][value="4"])
  end
end
