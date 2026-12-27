require "test_helper"

# What saving, changing or removing a category does to its dances and their heats.
class CategoryChangesTest < ActionDispatch::IntegrationTest
  setup do
    Event.current.update!(agenda_based_entries: true, include_open: true, include_closed: true, pro_heats: true)
    order = Category.maximum(:order)
    @main = Category.create!(name: 'Test Main', order: order + 1)
    @routines = Category.create!(name: 'Test Routines', order: order + 2, routines: true)
    @pros = Category.create!(name: 'Test Pros', order: order + 3, pro: true)
    @dance = Dance.create!(name: 'Test Waltz', order: 9001, open_category: @main, cost_override: 12, limit: 3)
    @entry = entries(:one)
  end

  teardown { Event.current = nil }

  def heat(dance, category = 'Open', entry = @entry)
    Heat.create!(dance: dance, category: category, entry: entry, number: 9000 + Heat.count)
  end

  def pro_entry
    lead, follow = %w[Leader Follower].map { |role| Person.create!(name: "Pro, #{role}", type: 'Professional', role: role, studio: studios(:one), back: (9001 if role == 'Leader')) }
    Entry.create!(lead: lead, follow: follow, age: ages(:one), level: levels(:one))
  end

  # Send what the page has, with changes, as a browser would
  def save(category, more = {})
    get edit_category_url(category.id, part: category.part)
    assert_response :success
    form = css_select('form').find { |f| f['action'].include?('categories') }
    fields = form.css('input, select').reject { |f| f['type'] == 'submit' || f['disabled'] || (%w[checkbox radio].include?(f['type']) && !f['checked']) }.
      map { |f| [f['name'], f.name == 'select' ? f.at('option[selected]')&.[]('value').to_s : f['value'].to_s] }.to_h.merge(more)
    post form['action'], params: URI.encode_www_form(fields)
    assert_response :redirect
  end

  test "a part of a category doesn't offer to remove one" do
    part = CatExtension.create!(category: @main, order: 9004, part: 2)
    get edit_category_url(part.id, part: 2)
    assert_response :success
    assert_select 'a[data-turbo-method=delete]', 0
  end

  test "a part of a category of routines can be saved" do
    part = CatExtension.create!(category: @routines, order: 9004, part: 2)
    save part, 'cat_extension[duration]' => '15'
    assert_equal 15, part.reload.duration
  end

  test "the name of a day becomes its date" do
    Event.current.update!(date: '2026-12-04 - 2026-12-06')
    @main.update!(day: 'Saturday')
    save @main
    assert_equal '2026-12-05', @main.reload.day
  end

  test "splits of a multi-dance aren't put together" do
    whole = Dance.create!(name: 'Test Multi', order: 9002, heat_length: 3, multi_category: @main)
    split = Dance.create!(name: 'Test Multi', order: -9002, heat_length: 3, multi_category: @main)
    heat = heat(split, 'Multi')
    save @main
    assert_equal split, heat.reload.dance
    assert_equal @main, split.reload.multi_category
    assert_equal @main, whole.reload.multi_category
  end

  test "dances of professionals stay when put there from their own page" do
    @dance.update!(open_category: @pros)
    heat = heat(@dance)
    save @pros
    assert_equal @pros, heat.reload.dance_category
  end

  test "a dance that isn't a copy stays in a category of routines" do
    @dance.update!(open_category: @routines)
    heat = heat(@dance)
    assert_no_difference('Dance.count') { save @routines }
    assert_equal @routines, heat.reload.dance_category
  end

  test "saving the category of a copy leaves the dance where it was" do
    Event.current.update!(agenda_based_entries: false)
    @routines.update!(routines: false)
    copy = Dance.create!(name: 'Test Waltz', order: -9001, open_category: @routines)
    save @routines
    assert_equal @main, @dance.reload.open_category
    assert_equal @routines, copy.reload.open_category
  end

  test "a new dance in a category of routines is a copy, and unchecking it takes it out" do
    save @routines, 'category[include][Open][Test Waltz]' => '1'
    copy = Dance.find_by!(open_category: @routines)
    assert_operator copy.order, :<, 0
    assert_equal [ 12, 3 ], [ copy.cost_override.to_i, copy.limit ]
    assert_equal @main, @dance.reload.open_category
    save @routines, 'category[include][Open][Test Waltz]' => '0'
    assert_not Dance.exists?(copy.id)
  end

  test "heats go along when a category gets its own set of dances, and back" do
    heat = heat(@dance)
    save @main, 'category[routines]' => '1'
    assert_operator heat.reload.dance.order, :<, 0
    assert_equal @main, heat.dance_category
    assert_nil @dance.reload.open_category
    save @main, 'category[routines]' => '0'
    assert_equal @dance, heat.reload.dance
    assert_equal @main, heat.dance_category
  end

  test "professionals only moves the dances of the category" do
    save @main, 'category[pro]' => '1'
    assert_equal [ nil, @main ], [ @dance.reload.open_category, @dance.pro_open_category ]
    save @main, 'category[pro]' => '0'
    assert_equal [ @main, nil ], [ @dance.reload.open_category, @dance.pro_open_category ]
  end

  test "removing a category of routines keeps its heats" do
    copy = Dance.create!(name: 'Test Waltz', order: -9001, open_category: @routines)
    heat = heat(copy)
    assert_no_difference('Heat.count') { delete category_url(@routines) }
    assert_equal @dance, heat.reload.dance
    assert_not Dance.exists?(copy.id)
    assert_not Category.exists?(@routines.id)
  end

  test "closed heats of professionals are in their own category" do
    @dance.update!(closed_category: @main, pro_closed_category: @pros)
    assert_equal @pros, heat(@dance, 'Closed', pro_entry).dance_category
    assert_equal @main, heat(@dance, 'Closed').dance_category
  end

  # The entries and heats the agenda has for a category
  def counts(category)
    get categories_url
    css_select('#categories tr').find { |row| row.at("a[href='#{edit_category_path(category)}']") }.css('td')[1, 2].map { |cell| cell.text.to_i }
  end

  test "the agenda has its heats when levels are kept apart" do
    Event.current.update!(heat_range_level: 0)
    heat(@dance)
    assert_equal [ 1, 1 ], counts(@main)
  end

  test "an entry in a multi-dance is counted once" do
    multi = Dance.create!(name: 'Test Multi', order: 9002, heat_length: 2, multi_category: @main)
    2.times { |i| Multi.create!(parent: multi, dance: dances(i.zero? ? :waltz : :tango), slot: i + 1) }
    heat(multi, 'Multi')
    assert_equal [ 1, 1 ], counts(@main)
  end

  test "a category isn't customized by saving it" do
    save @main
    get edit_category_url(@main)
    assert_select '#category_customize[checked]', 0
    save @main, 'category[customize]' => '1', 'category[split]' => '10'
    get edit_category_url(@main)
    assert_select '#category_customize[checked]', 1
  end

  test "heats that aren't in a category are in the total" do
    @dance.update!(open_category: nil)
    total = -> { get categories_url; css_select('#categories tfoot td').map { |cell| cell.text.to_i } }
    before = total.()
    heat(@dance)
    assert_equal before.map(&:succ), total.()
  end

  test "songs and multi-dances of a copy go to the dance" do
    { 'uncheck' => 0, 'convert' => 1, 'remove' => 1 }.each_with_index do |(how, heats), i|
      copy = Dance.create!(name: 'Test Waltz', order: -9001 - i, solo_category: @routines)
      song = Song.create!(dance: copy, title: how, order: 9001 + i)
      multi = Dance.create!(name: "Test Multi #{i}", order: 9010 + i, heat_length: 1)
      slot = Multi.create!(parent: multi, dance: copy, slot: 1)
      # As they could be entered once: led by someone who only follows
      heat = heat(copy, 'Solo', Entry.create!(@entry.attributes.except('id'))) if heats > 0
      heat.entry.update_columns(instructor_id: heat.entry.lead_id) if how == 'convert'
      case how
      when 'uncheck' then save @routines, 'category[include][Solo][Test Waltz]' => '0'
      when 'convert' then save @routines, 'category[routines]' => '0'
      else
        @routines.reload.update!(routines: true)
        delete category_url(@routines)
      end
      assert_not Dance.exists?(copy.id), how
      assert_equal [ @dance ] * 2, [ song.reload.dance, slot.reload.dance ], how
      assert_equal @dance, heat.reload.dance, how if heat
      @dance.reload.update!(solo_category: nil)
    end
  end
end
