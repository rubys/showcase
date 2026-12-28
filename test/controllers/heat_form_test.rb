require 'test_helper'

# Editing a heat: what's changed is what was asked for.
class HeatFormTest < ActionDispatch::IntegrationTest
  setup do
    @event = events(:one)
    @event.update!(locked: true, heat_range_cat: 0, assign_judges: 0)
    Event.current = @event
    @waltz, @tango = %w[Waltz Tango].map.with_index { |name, i| Dance.create!(name: "Form #{name}", order: 960 + i) }
  end

  def person(name, type, **more)
    back = type == 'Professional' ? (Person.maximum(:back) || 0) + 1 : nil
    Person.create!(name: "#{name}, Form", studio: studios(:one), type: type, role: type == 'Professional' ? 'Leader' : 'Follower', back: back, level: levels(:one), age: ages(:one), **more)
  end

  def heat(name = 'Fran', lead: nil, dance: @waltz, category: 'Closed', number: 5, **entry)
    lead ||= person("Teacher #{name}", 'Professional')
    entry = Entry.create!({ lead: lead, follow: person(name, 'Student'), age: ages(:one), level: levels(:one) }.merge(entry))
    Heat.create!(entry: entry, dance: dance, category: category, number: number)
  end

  # Save the form as a browser would, but for what's given.
  def save_form(heat, query = { primary: heat.entry.follow_id }, **changes)
    Event.current = nil
    get edit_heat_url(heat, query)
    assert_response :success
    fields = css_select('#heat-form input, #heat-form select').filter_map do |field|
      next if field['disabled'] || field['name'].blank?
      option = field.name == 'select' && (field.at('option[selected]') || field.at('option'))
      [field['name'], option ? option['value'] || option.text : field['value'].to_s]
    end.to_h
    post heat_url(heat), params: fields.merge(changes.to_h { |name, value| ["heat[#{name}]", value.to_s] })
    Heat.find(heat.id)
  end

  def about(heat) = [heat.number, heat.category, heat.dance_id, heat.ballroom, heat.entry_id]

  test "a heat keeps its place unless its dance is changed" do
    heat = heat()
    [true, false].each do |locked|
      @event.update!(locked: locked)
      [{ primary: heat.entry.follow_id }, {}].each { |query| assert_equal about(heat), about(save_form(heat, query)), [locked, query] }
    end

    assert_equal 0, save_form(heat, dance_id: @tango.id).number
    assert_equal @tango, Heat.find(heat.id).dance
  end

  test "a scratched heat stays scratched" do
    assert_equal(-5, save_form(heat(number: -5)).number)
  end

  test "a heat is given the number that's typed" do
    heat = heat()
    assert_equal 7.5, save_form(heat, number: '7.5').number
    save_form(heat, number: '')
    assert_equal 0, Heat.where(id: heat.id).pick('number')
  end

  test "a heat that's given a number among routines is danced there" do
    @event.update!(agenda_based_entries: true)
    usual, routines = %w[Usual Routines].map.with_index { |name, i| Category.create!(name: "Form #{name}", order: 960 + i, routines: name == 'Routines') }
    @waltz.update!(closed_category: usual)
    part = Dance.create!(name: @waltz.name, order: -960, closed_category: routines)
    heat('Olly', dance: part, number: 9)
    # Its open heats are among them too
    Dance.create!(name: @waltz.name, order: -961, open_category: routines).update_columns(id: 1)
    moved = save_form(heat, number: 9)
    assert_equal [9, part.id], [moved.number, moved.dance_id]
  end

  test "what the form doesn't ask or offer stays as it is" do
    @event.update!(track_ages: false)
    heat = heat(age: ages(:two))
    assert_equal about(heat), about(save_form(heat))

    # For solos only, from then on
    @event.update!(track_ages: true, solo_level_id: levels(:two).id)
    heat = heat('Lou', level: levels(:two))
    assert_equal about(heat), about(save_form(heat))
    assert_equal levels(:two), heat.entry.reload.level
  end

  test "a level that isn't there is a mistake" do
    save_form(heat, level: 99_999)
    assert_response :unprocessable_content
  end

  test "a judge who isn't there now keeps their heats" do
    @event.update!(assign_judges: 1)
    judges = %w[Al Jo Zoe].map { |name| person(name, 'Judge') }
    judges.first(2).each_with_index { |judge, i| Judge.create!(person: judge, present: i == 0) }
    heat = heat()
    score = Score.create!(heat: heat, judge: judges[1])
    save_form(heat)
    assert_equal judges[1], score.reload.judge
    get edit_heat_url(heat, primary: heat.entry.follow_id)
    assert_equal judges.map { |judge| judge.id.to_s } - css_select('#judge_id option').map { |option| option['value'] }, []
  end

  test "a heat stays in its category of the agenda" do
    @event.update!(agenda_based_entries: true)
    usual, other = %w[Usual Other].map.with_index { |name, i| Category.create!(name: "Form #{name}", order: 960 + i) }
    part = Dance.create!(name: @waltz.name, order: -960, closed_category: other)
    [part, @waltz].each { |dance| heat = heat("Fran #{dance.id}", dance: dance); assert_equal about(heat), about(save_form(heat)) }

    # In none, when there's a choice
    Dance.create!(name: @waltz.name, order: -961, closed_category: usual)
    heat = heat('Lou')
    assert_equal about(heat), about(save_form(heat))
    assert_equal ['None', 'Form Usual', 'Form Other'], css_select('#category-override option').map(&:text) if get(edit_heat_url(heat, primary: heat.entry.follow_id))
  end

  test "a heat moves to the competition that's chosen, and the part for its level" do
    one, two = %w[One Two].map.with_index do |name, i|
      dance = Dance.create!(name: "Form #{name}", order: 970 + i, heat_length: 3)
      part = Dance.create!(name: "Form #{name}", order: -970 - i, heat_length: 3)
      [dance, part].each { |parent| Multi.create!(parent: parent, dance: @waltz) }
      MultiLevel.create!(name: 'All', dance: part, start_level: 1, stop_level: Level.maximum(:id))
      [dance, part]
    end
    heat = heat(dance: one.last, category: 'Multi')
    assert_equal about(heat), about(save_form(heat))
    changed = save_form(heat, dance_id: two.first.id)
    assert_equal [two.last.id, 0], [changed.dance_id, changed.number]
  end

  test "limits count what each student dances" do
    @event.update!(dance_limit: 2)
    teacher = person('Terry', 'Professional')
    3.times { |i| heat("Other #{i}", lead: teacher, dance: @tango) }
    heat = heat(lead: teacher)
    Heat.create!(entry: heat.entry, dance: @tango, category: 'Closed', number: 6)
    Heat.create!(entry: heat.entry, dance: @tango, category: 'Closed', number: -7)
    assert_equal @tango, save_form(heat, dance_id: @tango.id).dance

    another = Heat.create!(entry: heat.entry, dance: @waltz, category: 'Closed', number: 8)
    assert_equal @waltz, save_form(another, dance_id: @tango.id).dance
    assert_response :unprocessable_content
    assert_select '#error_explanation li', 'Dance limit of 2 reached for Closed.'

    # Closed or open, it's the same number of them
    @event.update!(heat_range_cat: 1)
    assert_equal 'Open', save_form(heat, category: 'Open').category
  end

  test "goes back to who it was opened from after scratching" do
    heat = heat()
    get edit_heat_url(heat, primary: heat.entry.follow_id)
    fields = css_select("form.button_to[action='#{heat_path(heat)}'] input").to_h { |field| [field['name'], field['value'].to_s] }
    post heat_url(heat), params: fields
    assert_redirected_to person_url(heat.entry.follow_id)
  end

  test "goes back to the agenda once what's wrong is put right" do
    @event.update!(dance_limit: 1)
    heat = heat()
    Heat.create!(entry: heat.entry, dance: @tango, category: 'Closed', number: 6)
    save_form(heat, { primary: heat.entry.follow_id, return_to: '/heats?cat=x' }, dance_id: @tango.id)
    assert_response :unprocessable_content
    assert_select '#heat-form input[name=return-to][value=?]', '/heats?cat=x'
  end

  test "a heat can be put in a category of another dance" do
    @event.update!(agenda_based_entries: true)
    %w[One Two].each_with_index do |name, i|
      category = Category.create!(name: "Form #{name}", order: 960 + i)
      i == 0 ? @tango.update!(closed_category: category) : Dance.create!(name: @tango.name, order: -960, closed_category: category)
    end
    Category.create!(name: 'Form Routines', order: 970, routines: true)
    [true, false].each do |by_agenda|
      @event.update!(agenda_based_entries: by_agenda)
      post agenda_dances_url, params: { id: @tango.id, solo: false }, as: :json, headers: { Accept: 'text/vnd.turbo-stream.html' }
      assert_includes response.body, 'name="heat[dance_id]"'
      assert_equal ['Form One', 'Form Two'], response.body.scan(/<option[^>]*>([^<]*)/).flatten
    end
  end

  test "asks before a heat is removed" do
    heat = heat(number: 0)
    get edit_heat_url(heat, primary: heat.entry.follow_id)
    # Turbo is who asks
    assert_select 'form[data-turbo-confirm] button:not([data-turbo=false])', 'Remove this heat'
  end
end
