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
end
