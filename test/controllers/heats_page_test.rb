require 'test_helper'

# Moving heats on the agenda page, and what's sent back to it.
class HeatsPageTest < ActionDispatch::IntegrationTest
  setup do
    @event = events(:one)
    @event.update!(heat_range_level: 1, heat_order: 'L', max_heat_size: 9, assign_judges: 0)
    Event.current = @event
    Heat.update_all(number: 0)
    Heat.where(number: 0).destroy_all
    @category = Category.create!(name: 'Moves & More', order: 900)
    @dance = Dance.create!(name: 'Moves Waltz', order: 900, closed_category: @category, solo_category: @category)
  end

  def couple(name)
    back = (Person.maximum(:back) || 0) + 1
    lead = Person.create!(name: "#{name}, Lead", studio: studios(:one), type: 'Professional', back: back)
    follow = Person.create!(name: "#{name}, Follow", studio: studios(:one), type: 'Student', level: levels(:one), age: ages(:one))
    Entry.create!(lead: lead, follow: follow, age: ages(:one), level: levels(:one))
  end

  def heat(name, number, dance: @dance, category: 'Closed')
    Heat.create!(entry: couple(name), dance: dance, category: category, number: number)
  end

  def solo(name, number, order)
    heat(name, number, category: 'Solo').tap { |heat| Solo.create!(heat: heat, order: order) }
  end

  # An entry that was made before a check that it doesn't pass
  def outdated(heat)
    heat.entry.update_columns(instructor_id: people(:instructor_two).id)
    assert_not heat.entry.reload.valid?
    heat
  end

  def drop(source, target, section = 'cat-moves-more', **more)
    post drop_heats_url, as: :json, headers: { Accept: 'text/vnd.turbo-stream.html' }, params: { source: source.to_s, target: target.to_s, id: section, **more }
  end

  # (A heat remembers its number, even when reloaded.)
  def numbers(*heats) = heats.map { |heat| Heat.find(heat.id).number }

  test "moves heats whose entry wouldn't be accepted now" do
    first, second, third = outdated(heat('First', 1)), heat('Second', 3), outdated(heat('Third', 5))
    post renumber_heats_url
    assert_equal [1, 2, 3], numbers(first, second, third)

    drop third.id, '-1'
    assert_response :success
    assert_equal 1, Heat.find(third.id).number

    drop '-1', '-2', shift: true
    assert_equal [2, 2, 2], numbers(first, second, third)

    delete heat_url(first)
    assert_equal(-2, Heat.find(first.id).number)
  end

  test "schedules a heat whose entry wouldn't be accepted now" do
    heat('First', 1)
    late = outdated(heat('Late', 0))
    post schedule_heats_url
    assert_redirected_to heats_url
    assert_equal 1, Heat.find(late.id).number
  end

  test "a solo that's moved stays there when redoing the agenda" do
    solos = [solo('First', 1, 901), solo('Second', 2, 902), solo('Third', 3, 903)]
    drop '-3', '-1'
    assert_response :success
    assert_equal [2, 3, 1], numbers(*solos)
    assert_equal [902, 903, 901], solos.map { |heat| heat.solo.reload.order }

    post redo_heats_url
    assert_equal [2, 3, 1], numbers(*solos)
  end

  test "undoing the move of a solo undoes its order" do
    solos = [solo('First', 1, 901), solo('Second', 2, 902), solo('Third', 3, 903)]
    solos.each { |heat| heat.update_columns(prev_number: heat.number) }
    drop '-3', '-1'
    post undo_heats_url
    assert_equal [1, 2, 3], numbers(*solos)
    assert_equal [901, 902, 903], solos.map { |heat| heat.solo.reload.order }
  end

  test "a part without heats doesn't affect which part heats are in" do
    @category.update!(split: '1')
    second = CatExtension.create!(category: @category, order: 901, part: 2, start_heat: 2)
    CatExtension.create!(category: @category, order: 902, part: 3)
    heats = [heat('First', 1), heat('Second', 2), heat('Late', 0)]
    assert_equal [@category, second, @category], heats.map { |heat| Heat.find(heat.id).dance_category }
  end

  test "keeps heats in their part of a category when renumbering" do
    @category.update!(split: '2')
    part = CatExtension.create!(category: @category, order: 901, part: 2, start_heat: 13)
    heats = [heat('First', 11), heat('Second', 12), heat('Third', 13), heat('Fourth', 14)]
    parts = -> { heats.map { |heat| Heat.find(heat.id).dance_category } }
    before = parts.call
    assert_equal [@category, @category, part, part], before

    post renumber_heats_url
    assert_equal [1, 2, 3, 4], numbers(*heats)
    assert_equal before, parts.call
  end

  test "shows a couple moved in what isn't in any category" do
    dance = Dance.create!(name: 'Loose Waltz', order: 950)
    first, _second = heat('First', 1, dance: dance), heat('Second', 2, dance: dance)
    drop first.id, '-2', 'cat-uncategorized'
    assert_response :success
    assert_select 'turbo-stream[target=cat-uncategorized]'
    assert_equal 2, Heat.find(first.id).number
  end

  test "shows the section that a heat was moved in when a category has several" do
    other = Dance.create!(name: 'Other Waltz', order: 951, closed_category: Category.create!(name: 'Between', order: 950))
    [heat('First', 1), heat('Second', 2), heat('Middle', 3, dance: other)]
    fourth, fifth = heat('Fourth', 4), heat('Fifth', 5)
    drop '-5', '-4', 'cat-moves-more-continued-'
    assert_equal [5, 4], numbers(fourth, fifth)
    assert_select 'turbo-stream[target=cat-moves-more-continued-]'
  end

  test "offers to move heats in every section of a locked agenda" do
    other = Dance.create!(name: 'Other Waltz', order: 951)
    [heat('First', 1), heat('Second', 2), heat('Loose', 3, dance: other), heat('Third', 4), heat('Late', 0)]
    dance = Dance.create!(name: 'Between Waltz', order: 952, closed_category: Category.create!(name: 'Between', order: 950))
    heat('Between', 3.5, dance: dance)
    sections = %w[moves-more moves-more-continued- between uncategorized]

    draggable = -> { sections.select { |cat| get heats_url(cat: cat); css_select("#cat-#{cat} tr[draggable=true]").any? } }
    assert_empty draggable.call
    @event.update!(locked: true)
    assert_equal sections, draggable.call
    get heats_url(cat: 'unscheduled')
    assert_select '#cat-unscheduled'
    assert_select '[draggable=true]', count: 0
  end

  test "shows a move of a heat that's all scratched" do
    heats = [heat('Gone', -1), heat('Second', 2)]
    drop '-1', '-2'
    assert_response :success
    assert_equal [-2, 1], numbers(*heats)
    assert_select 'turbo-stream[target=cat-moves-more]'
  end

  test "shows a move when levels are kept apart" do
    @event.update!(heat_range_level: 0)
    [heat('First', 1), heat('Second', 2)]
    section = "cat-#{levels(:one).name} Moves & More".downcase.gsub(/[^\w]+/, '-')
    drop '-2', '-1', section
    assert_response :success
    assert_select "turbo-stream[target=#{section}]"
  end

  test "shows the same about each couple after moving a heat" do
    @event.update!(locked: true, backnums: true, track_ages: true, column_order: 0)
    multi = Dance.create!(name: 'Moves All Around', order: 953, heat_length: 2, multi_category: @category)
    2.times { |i| Multi.create!(parent: multi, dance: @dance, slot: i + 1) }
    heats = [heat('First', 1), heat('Second', 2), heat('Third', 3, dance: multi, category: 'Multi')]

    drop heats.first.id, '-2'
    moved = Nokogiri::HTML5.fragment(css_select('turbo-stream template').first.inner_html).css('table').map { |table| table.text.squish }
    get heats_url(cat: 'moves-more')
    shown = css_select('#cat-moves-more table').map { |table| table.text.squish }
    assert_equal 2, shown.length
    assert_equal shown, moved
  end

  test "has each button once after moving a heat" do
    heats = [heat('First', 1), heat('Second', 2), heat('Third', 4), heat('Gone', -5)]
    heats.each { |heat| heat.update_columns(prev_number: heat.number) }
    drop heats.first.id, '-2'
    assert_select 'turbo-stream[target=renumber] #renumber' do
      %w[Clean Renumber Undo].each { |name| assert_select 'button', { text: name, count: 1 } }
    end

    get heats_url
    assert_select '#renumber' do
      %w[Clean Renumber Undo].each { |name| assert_select 'button', { text: name, count: 1 } }
    end
  end

  test "doesn't schedule a solo in the heat of another" do
    solo('First', 1, 901)
    late = solo('Late', 0, 902)
    post schedule_heats_url
    assert_equal 0, Heat.find(late.id).number
    assert_equal 'no heats scheduled', flash[:notice]
  end

  test "doesn't schedule someone with whom they avoid" do
    there, late = heat('There', 1), heat('Late', 0)
    there.entry.follow.update!(exclude: late.entry.follow)
    post schedule_heats_url
    assert_equal 0, Heat.find(late.id).number

    there.entry.follow.update!(exclude: nil)
    late.entry.follow.update!(exclude: there.entry.follow)
    post schedule_heats_url
    assert_equal 0, Heat.find(late.id).number

    late.entry.follow.update!(exclude: nil)
    post schedule_heats_url
    assert_equal 1, Heat.find(late.id).number
  end

  test "goes back to where it was on the agenda" do
    first = heat('First', 1)
    scratched = heat('Gone', -2)
    get heats_url(cat: 'moves-more')
    back = css_select("#heat_#{first.id} input[name=return_to]").first['value']
    get back
    assert_select "#heat_#{first.id}"

    post toggle_lock_category_url(@category)
    follow_redirect!
    assert_select '#cat-moves-more'

    get person_url(scratched.entry.follow)
    link = css_select('a').map { |a| a['href'] }.find { |href| href.include?('#heat-') }
    get link
    assert_select "##{link.split('#').last} #heat_#{scratched.id}"
  end

  test "gives a couple that's scheduled late to the judge with the fewest in their heat" do
    @event.update!(assign_judges: 1, locked: true)
    Person.where(type: 'Judge').where.not(id: Score.select(:judge_id)).each(&:destroy)
    one, two = %w[One Two].map { |name| Person.create!(name: "#{name}, Judge", studio: studios(:one), type: 'Judge') }
    Judge.where.not(person: [one, two]).update_all(present: false)
    Person.where(type: 'Judge').where.not(id: [one, two]).each { |judge| Judge.find_or_create_by!(person: judge).update!(present: false) }
    [one, one, one, two].each_with_index { |judge, i| Score.create!(heat: heat("Couple#{i}", 1), judge: judge) }
    late, later = heat('Late', 0), heat('Later', 0)
    apart = heat('Apart', 0, dance: Dance.create!(name: 'Unique Waltz', order: 960))

    post schedule_heats_url
    assert_equal [1, 1, 0], numbers(late, later, apart)
    assert_equal [two.id, two.id], Score.where(heat: [late, later]).pluck(:judge_id)
    assert_empty Score.where(heat: apart)
  end

  test "tells the counter when heats are moved" do
    @event.update!(locked: true)
    [heat('First', 1), heat('Second', 2)]
    Score.create!(heat: Heat.find_by(number: 1), judge: people(:Judy), value: '1')
    assert_enqueued_with(job: TurboCable::BroadcastJob) { drop '-2', '-1' }
  end

  test "shows when a heat between two others starts" do
    @event.update!(date: '2026-10-16', heat_length: 90, include_times: true, locked: true)
    Category.where.not(id: @category.id).update_all(time: nil, day: nil, duration: nil)
    @category.update!(time: '10:00')
    [heat('First', 1), heat('Second', 2), heat('Between', 2.5), heat('Third', 3), heat('Late', 0)]
    early = heat('Early', 0)
    early.entry.follow.update!(available: '<2026-10-16T10:01')

    get heats_url(cat: 'moves-more')
    assert_equal ['- 10:00 AM', '- 10:01 AM', '- 10:03 AM', '- 10:04 AM'], css_select('#cat-moves-more span.text-base').map { |at| at.text.squish.upcase }
    post schedule_heats_url
    assert_equal 1, Heat.find(early.id).number
  end

  test "anyone's list of heats has times only if they're to be shown" do
    @event.update!(date: '2026-10-16', heat_length: 90, include_times: true)
    @category.update!(time: '10:00')
    heat('First', 1)
    get public_heats_url
    assert_select 'thead span.text-slate-600', /10:00/

    @event.update!(include_times: false)
    get public_heats_url
    assert_select 'thead'
    assert_select 'thead span.text-slate-600', 0
  end

  test "a heat takes as long as the longest of its dances" do
    @event.update!(date: '2026-10-16', heat_length: 60, include_times: true)
    Category.where.not(id: @category.id).update_all(time: nil, day: nil, duration: nil)
    @category.update!(time: '10:00')
    short, long = [2, 5].map { |n| Dance.create!(name: "Moves #{n}", order: 960 + n, heat_length: n, multi_category: @category) }
    [heat('Short', 1, dance: short, category: 'Multi'), heat('Long', 1, dance: long, category: 'Multi'), heat('Next', 2)]
    get heats_url(cat: 'moves-more')
    assert_equal ['- 10:00 AM', '- 10:05 AM'], css_select('#cat-moves-more span.text-base').map { |at| at.text.squish.upcase }
  end
end
