require 'test_helper'

# What must hold however the heats come out: people who avoid each other are kept apart, locked
# categories stay as they are, heats keep to their size, and the same entries give the same agenda.
class HeatSchedulerRulesTest < ActiveSupport::TestCase
  class Scheduler
    include HeatScheduler

    def generate_agenda
      @start = []
      @heats = []
    end
  end

  setup do
    @scheduler = Scheduler.new
    @event = events(:one)
    @event.update!(heat_order: 'L', max_heat_size: 9)
    Event.current = @event
    Heat.update_all(number: -1)
    @category = Category.create!(name: 'Rules', order: 900)
    @dance = Dance.create!(name: 'Rules Waltz', order: 900, closed_category: @category,
      solo_category: @category, multi_category: @category)
  end

  def couple(name)
    back = (Person.maximum(:back) || 0) + 1
    lead = Person.create!(name: "#{name}, Lead", studio: studios(:one), type: 'Professional', back: back)
    follow = Person.create!(name: "#{name}, Follow", studio: studios(:one), type: 'Student', level: levels(:one), age: ages(:one))
    Entry.create!(lead: lead, follow: follow, age: ages(:one), level: levels(:one))
  end

  def heat(entry, number = 0, dance: @dance, category: 'Closed')
    Heat.create!(entry: entry, dance: dance, category: category, number: number)
  end

  # The heats in the order they're danced, each as the ids of who's in it
  def layout(heats)
    Heat.where(id: heats, number: 1..).group_by(&:number).sort.map { |_, list| list.map(&:id).sort }
  end

  test "keeps people apart when only one of them avoids the other" do
    first, second = couple('First'), couple('Second')
    first.follow.update!(exclude: second.follow)
    heats = [heat(first), heat(second)]

    @scheduler.schedule_heats
    assert_equal 2, layout(heats).length
  end

  test "stops avoiding someone when the heat that did is taken out" do
    first, second = couple('First'), couple('Second')
    first.follow.update!(exclude: second.follow)
    HeatScheduler::Group.set_knobs
    group = HeatScheduler::Group.new
    kept, avoiding, avoided = heat(couple('Third')), heat(first), heat(second)
    assert group.add?(900, 0, 0, 1, 1, kept)
    assert group.add?(900, 0, 0, 1, 1, avoiding)
    assert_not group.add?(900, 0, 0, 1, 1, avoided)
    group.remove(900, 0, 0, 1, 1, avoiding)
    assert group.add?(900, 0, 0, 1, 1, avoided)
  end

  test "keeps every part of a locked category" do
    heats = 6.times.map { |i| heat(couple("Couple #{i}"), 6 - i) }
    @category.update!(locked: true, split: '2')
    before = layout(heats)
    assert_equal 6, before.length

    @scheduler.schedule_heats
    assert_equal before, layout(heats)
    assert_equal 2, @category.extensions.count
    assert @category.reload.locked
  end

  test "keeps the multi-dances of a locked category in their own heats" do
    @dance.update!(heat_length: 3)
    other = Dance.create!(name: 'Rules Smooth', order: 901, heat_length: 3, multi_category: @category)
    heats = [heat(couple('First'), 1, category: 'Multi'), heat(couple('Second'), 2, dance: other, category: 'Multi')]
    @category.update!(locked: true)

    @scheduler.schedule_heats
    assert_equal heats.map { |heat| [heat.id] }, layout(heats)

    @category.update!(locked: false)
    @scheduler.schedule_heats
    assert_equal 1, layout(heats).length
  end

  test "moves a heat to where someone is available only if the category has room" do
    @category.update!(max_heat_size: 2)
    full = [heat(couple('First'), 1), heat(couple('Second'), 1)]
    late = couple('Late')
    late.lead.update!(available: '<2026-01-01T12:00')
    moved = heat(late, 3)
    times = [[1.0, Time.parse('2026-01-01T11:00')], [2.0, Time.parse('2026-01-01T11:02')], [3.0, Time.parse('2026-01-01T13:00')]]

    @scheduler.rescue_single_heat(moved, [late.lead], times)
    assert_equal 3, moved.reload.number

    full.last.update!(number: 2)
    @scheduler.rescue_single_heat(moved, [late.lead], times)
    assert_equal 1, moved.reload.number
  end

  test "schedules solos with the same order by when they were entered" do
    heats = 30.times.map { |i| heat(couple("Couple #{i}"), category: 'Solo') }
    heats.each_with_index { |heat, i| Solo.new(heat: heat, order: i % 2).save!(validate: false) } # some events have such

    @scheduler.schedule_heats
    evens, odds = heats.partition { |heat| heat.solo.order == 0 }
    assert_equal (evens + odds).map { |heat| [heat.id] }, layout(heats)
  end

  test "schedules blocks that are alike by when they were entered" do
    @event.update!(heat_order: 'B', max_heat_size: 1)
    heats = 12.times.map { |i| heat(couple("Couple #{i}")) }

    @scheduler.schedule_heats
    assert_equal heats.map { |heat| [heat.id] }, layout(heats)
  end

  test "keeps heats to the size of their own category when a dance is in several" do
    other = Category.create!(name: 'Rules Two', order: 901)
    split = Dance.create!(name: @dance.name, order: -900, multi_category: other)
    @category.update!(max_heat_size: 2)
    small = 4.times.map { |i| heat(couple("Couple #{i}"), category: 'Multi') }
    large = 4.times.map { |i| heat(couple("Other #{i}"), dance: split, category: 'Multi') }

    %w[L D R].each do |order|
      @event.update!(heat_order: order)
      @scheduler.schedule_heats
      assert_equal [2, 2], layout(small).map(&:length), order
      assert_equal [4], layout(large).map(&:length), order
    end
  end

  test "keeps blocks to the size of their category" do
    @event.update!(heat_order: 'B')
    @category.update!(max_heat_size: 2)
    heats = 4.times.map { |i| heat(couple("Couple #{i}")) }

    @scheduler.schedule_heats
    assert_equal [2, 2], layout(heats).map(&:length)
  end

  test "treats professionals the same whatever the number of a dance" do
    @event.update!(heat_range_cat: 1, pro_heats: true)
    @dance.update!(open_category: @category)
    amateur, pro = heat(couple('Amateur'), category: 'Open'), couple('Pro')
    pro.follow.update!(type: 'Professional', level: nil, age: nil)
    pro = heat(pro.reload, category: 'Open')

    [@dance.order, @dance.id].each do |order|
      Dance.where(order: order).where.not(id: @dance.id).update_all(order: 1900)
      @dance.update!(order: order)
      @scheduler.schedule_heats
      assert_equal [[amateur.id], [pro.id]], layout([amateur, pro])
    end
  end

  test "leaves heats without a place out of swaps for availability" do
    late, other, there = couple('Late'), couple('Other'), couple('There')
    late.lead.update!(available: '<2026-01-01T12:00')
    unscheduled = [heat(late), heat(other)]
    scheduled = heat(there, 1)
    times = [Time.parse('2026-01-01T13:00'), Time.parse('2026-01-01T11:00')]
    @scheduler.define_singleton_method(:generate_agenda) do
      @start = times
      @heats = [[0, unscheduled], [1, [scheduled]]]
    end

    @scheduler.exchange_heats([late.lead])
    assert_equal 1, scheduled.reload.number
    assert_equal [0, 0], unscheduled.map { |heat| heat.reload.number }
  end

  test "doesn't swap a heat with those without a place" do
    late = couple('Late')
    late.lead.update!(available: '>2026-01-01T12:00')
    unscheduled = [heat(couple('First')), heat(couple('Second'))]
    scheduled = heat(late, 1)
    times = [Time.parse('2026-01-01T13:00'), Time.parse('2026-01-01T11:00')]
    @scheduler.define_singleton_method(:generate_agenda) do
      @start = times
      @heats = [[0, unscheduled], [1, [scheduled]]]
    end

    @scheduler.exchange_heats([late.lead])
    assert_equal [0, 0], unscheduled.map { |heat| heat.reload.number }
  end

  test "leaves a solo alone on the floor" do
    late = couple('Late')
    late.lead.update!(available: '<2026-01-01T12:00')
    solos = [heat(couple('Other'), 1, category: 'Solo'), heat(late, 2, category: 'Solo')]
    solos.each_with_index { |heat, i| Solo.create!(heat: heat, order: 900 + i) }
    times = [[1.0, Time.parse('2026-01-01T11:00')], [2.0, Time.parse('2026-01-01T13:00')]]

    @scheduler.rescue_single_heat(solos.last, [late.lead], times)
    assert_equal 2, solos.last.reload.number
  end

  test "moves heats for availability when their entry wouldn't be accepted now" do
    late = couple('Late')
    late.lead.update!(available: '<2026-01-01T12:00')
    heats = [heat(couple('First'), 1), heat(late, 2)]
    late.update_columns(instructor_id: people(:instructor_two).id)
    assert_not late.reload.valid?
    times = [nil, Time.parse('2026-01-01T11:00'), Time.parse('2026-01-01T13:00')]
    @scheduler.define_singleton_method(:generate_agenda) do
      @start = times
      @heats = [[1, [heats.first]], [2, [heats.last]]]
    end

    @scheduler.exchange_heats([late.lead])
    assert_equal [2, 1], heats.map { |heat| heat.reload.number }
  end
end
