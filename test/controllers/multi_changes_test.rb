require "test_helper"

# Multi-dances and their splits: nothing is lost or changed that wasn't asked for.
class MultiChangesTest < ActionDispatch::IntegrationTest
  setup do
    Event.current.update!(track_ages: true, pro_heats: true)
    # (Those in the fixtures aren't in a row.)
    at = [Level.maximum(:id), Age.maximum(:id)].max + 1
    @levels = 3.times.map { |i| Level.create!(id: at + i, name: "Split Level #{i}") }
    @ages = 2.times.map { |i| Age.create!(id: at + i, category: "S#{i}", description: "Split Age #{i}") }
    @pro = Person.create!(name: "Pro, Splits", type: "Professional", studio: studios(:one), role: "Both", back: 9001)
    @waltz, @tango = %w[Waltz Tango].map.with_index { |n, i| Dance.create!(name: "Split #{n}", order: 9001 + i) }
    @multi = Dance.create!(name: "Split Two Dance", order: 9010, heat_length: 2, cost_override: 15)
    Multi.create!(parent: @multi, dance: @waltz, slot: 1)
    Multi.create!(parent: @multi, dance: @tango, slot: 2)
    @backs = 9100
  end

  # A heat for a student who leads or follows
  def heat(level, age: @ages.first, leads: true)
    student = Person.create!(name: "Student, Split #{@backs += 1}", type: "Student", studio: studios(:one),
      role: leads ? "Leader" : "Follower", level: level, age: age, back: leads ? @backs : nil)
    people = leads ? { lead: student, follow: @pro } : { lead: @pro, follow: student }
    entry = Entry.create!(level: level, age: age, **people)
    Heat.create!(number: 0, entry: entry, dance: @multi, category: "Multi")
  end

  def split(on: nil, **fields)
    post split_multi_entries_path, params: { dance: @multi.id, dance_id: @multi.id, multi_level_id: on&.id, **fields }.compact
    assert_response :redirect
  end

  def parts = MultiLevel.where(dance: Dance.where(name: @multi.name)).order(:id)
  def placed(heats) = heats.map { |h| h.reload.dance_id }

  test "choosing All for the second couple type keeps every heat" do
    heats = [heat(@levels[0]), heat(@levels[0], leads: false)]
    split couple_split: "amateur_lead_follow"
    assert_equal ["Amateur Lead", "Amateur Follow"], parts.map(&:couple_type)
    split on: parts.last, couple_split: ""
    assert_equal [@multi.id] * 2, placed(heats)
    assert_empty parts
    assert_empty Dance.where(name: @multi.name, order: ...0)
  end

  test "combining couple types takes in all that have a level in common" do
    heats = [heat(@levels[0]), heat(@levels[0], leads: false), heat(@levels[1], leads: false), heat(@levels[2])]
    split couple_split: "amateur_lead_follow"
    split on: parts.find_by(couple_type: "Amateur Follow"), couple_split: ""
    assert_empty parts
    assert_equal [@multi.id], placed(heats).uniq
  end

  test "levels that are split by age change together" do
    heats = [heat(@levels[0]), heat(@levels[0], age: @ages.last), heat(@levels[1]), heat(@levels[1], age: @ages.last), heat(@levels[2])]
    split stop_level: @levels[1].id
    split on: parts.first, stop_age: @ages.first.id
    first = parts.find { |ml| ml.stop_age == @ages.first.id }
    split on: first, stop_level: @levels[0].id
    aged = parts.select(&:start_age)
    assert_equal [@levels[0].id] * 2, aged.map(&:stop_level)
    assert_equal 1, placed(heats[2..]).uniq.length
    assert_equal 3, placed(heats).uniq.length
    assert_equal aged.length, aged.map(&:name).uniq.length
  end

  test "a change that would leave couples out isn't made" do
    heat(@levels[0])
    heat(@levels[1])
    split stop_level: @levels[0].id
    other = Person.create!(name: "Pro, Another", type: "Professional", studio: studios(:one), role: "Follower")
    entry = Entry.create!(level: @levels[1], age: @ages.first, lead: @pro, follow: other)
    pros = Heat.create!(number: 0, entry: entry, dance: parts.last.dance, category: "Multi")
    couple = Person.create!(name: "Student, Follows", type: "Student", studio: studios(:one), role: "Follower", level: @levels[1], age: @ages.first)
    leader = Person.create!(name: "Student, Leads", type: "Student", studio: studios(:one), role: "Leader", level: @levels[1], age: @ages.first, back: 9300)
    entry = Entry.create!(level: @levels[1], age: @ages.first, lead: leader, follow: couple, instructor: @pro)
    Heat.create!(number: 0, entry: entry, dance: parts.last.dance, category: "Multi")
    before = parts.map(&:attributes)
    split on: parts.last, couple_split: "pro_am_vs_amateur"
    assert_equal before, parts.map(&:attributes)
    assert_equal parts.last.dance_id, pros.reload.dance_id
    assert_match(/Nothing was changed: that would leave 1 couple/, flash[:notice])
  end

  test "a competition with an old entry can be split" do
    heat(@levels[0])
    old = heat(@levels[1])
    old.entry.update_columns(instructor_id: old.entry.lead_id)
    split stop_level: @levels[0].id
    assert_equal parts.last.dance_id, old.reload.dance_id
  end

  test "a split has the multi-dance's price and numbers" do
    heat(@levels[0])
    heat(@levels[1])
    split stop_level: @levels[0].id
    dance = parts.last.dance
    assert_operator dance.order, :<, 0
    assert_equal 15, dance.cost_override
    assert_equal [[@waltz.id, 1], [@tango.id, 2]], dance.multi_children.map { |m| [m.dance_id, m.slot] }.sort
  end

  test "changing or removing a multi-dance does the same to its splits" do
    heat(@levels[0])
    moved = heat(@levels[1])
    split stop_level: @levels[0].id
    dance = parts.last.dance
    patch multi_url(@multi), params: { dance: { name: "Renamed", heat_length: 3, cost_override: 20, multi: { @waltz.name => "0", @tango.name => "1" } } }
    dance.reload
    assert_equal ["Renamed", 3, 20], [dance.name, dance.heat_length, dance.cost_override]
    assert_equal [[@tango.id, 1]], dance.multi_children.reload.map { |m| [m.dance_id, m.slot] }
    delete multi_url(@multi)
    assert_not Dance.exists?(dance.id)
    assert_not Heat.exists?(moved.id)
  end

  test "hidden copies of a dance aren't added" do
    copy = Dance.create!(name: @waltz.name, order: Dance.minimum(:order).clamp(..0) - 1)
    get edit_multi_url(@multi)
    assert_select "label", text: @waltz.name, count: 1
    patch multi_url(@multi), params: { dance: { name: @multi.name, multi: { @waltz.name => "1", @tango.name => "2" } } }
    assert_equal [@waltz.id, @tango.id].sort, @multi.multi_children.reload.map(&:dance_id).sort
    assert_not_includes @multi.multi_children.map(&:dance_id), copy.id
  end

  test "a form that can't be saved keeps the dances and where it goes" do
    patch multi_url(@multi), params: { dance: { name: "", multi: { @waltz.name => "1" } } }
    assert_response :unprocessable_content
    assert_select "form[action=?]", multi_path(@multi)
    assert_select "input[type=checkbox][checked][name=?]", "dance[multi][#{@waltz.name}]"
  end

  test "a category is only suggested for a new multi-dance" do
    Dance.where.not(multi_category_id: nil).update_all(multi_category_id: nil)
    Dance.create!(name: "In the agenda", order: 9020, heat_length: 2, multi_category: categories(:one))
    get edit_multi_url(@multi)
    assert_select "#dance_multi_category_id option[selected]", 0
    get new_multi_url
    assert_select "#dance_multi_category_id option[selected]", 1
  end

  test "resetting ages keeps both instructors" do
    Age.find_or_create_by!(id: 1) { |age| age.category = "All"; age.description = "All" }
    other = Person.create!(name: "Pro, Second", type: "Professional", studio: studios(:one), role: "Both")
    student = heat(@levels[0]).entry.lead
    partner = heat(@levels[0], leads: false).entry.follow
    entries = [@pro, other].map { |pro| Entry.create!(level: @levels[0], age: @ages.first, lead: student, follow: partner, instructor: pro) }
    post reset_ages_entries_url
    assert_equal [@pro.id, other.id].sort, Entry.where(id: entries).map(&:instructor_id).sort
  end

  test "a new multi-dance can have semi-finals" do
    post multis_url, params: { dance: { name: "With Semi-finals", heat_length: 2, semi_finals: "1", multi: { @waltz.name => "1" } } }
    assert Dance.find_by(name: "With Semi-finals").semi_finals
  end

  test "the phone's menu for a split has the same levels as the table's" do
    heat(@levels[0])
    heat(@levels[1])
    heat(@levels[0], leads: false)
    split couple_split: "amateur_lead_follow"
    split on: parts.first, stop_level: @levels[0].id
    get dance_entries_url(@multi)
    menus = css_select("form:has(input[name=multi_level_id][value='#{parts.first.id}']) select[name=stop_level]")
    assert_equal [@levels.first(2).map(&:id)] * 2, menus.map { |menu| menu.css("option").map { |option| option["value"].to_i } }
  end

  test "All for a split that nobody is in takes in nobody" do
    old = heat(@levels[0], age: @ages.last)
    MultiLevel.create!(name: "Everyone", dance: @multi, start_level: @levels[0].id, stop_level: @levels[0].id, start_age: @ages.first.id, stop_age: @ages.last.id)
    hidden = Dance.create!(name: @multi.name, order: -9001, heat_length: 2)
    empty = MultiLevel.create!(name: "Nobody", dance: hidden, couple_type: "Amateur Lead", start_level: @levels[0].id, stop_level: @levels[0].id, start_age: @ages.last.id, stop_age: @ages.first.id)
    split on: empty, couple_split: ""
    assert_nil flash[:notice]
    assert_equal [@ages.last.id, @ages.first.id], [empty.reload.start_age, empty.stop_age]
    assert_equal [@multi.id], placed([old])
  end

  test "resetting ages includes entries that are no longer valid" do
    Age.find_or_create_by!(id: 1) { |age| age.category = "All"; age.description = "All" }
    entry = heat(@levels[0]).entry
    @pro.update_columns(type: "Student")
    assert_not entry.reload.valid?
    post reset_ages_entries_url
    assert_equal 1, entry.reload.age_id
  end
end
