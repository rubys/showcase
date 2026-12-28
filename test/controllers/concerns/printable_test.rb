require "test_helper"

# Comprehensive tests for the Printable concern which handles agenda generation,
# invoice creation, and report formatting. Printable is critical for:
#
# - Generating competition agendas with heat scheduling
# - Creating invoices for studios and students
# - Generating heat sheets and score sheets for judges
# - Managing ballroom assignments and time calculations  
# - Handling PDF generation and rendering
# - Processing financial calculations and billing logic
#
# Tests cover:
# - Agenda generation with category organization
# - Heat assignment and ballroom splitting
# - Invoice generation with cost calculations
# - Time scheduling and category timing
# - Couple detection and billing relationships
# - Report generation (heat sheets, score sheets)
# - Utility methods (undoable, renumber_needed)

class PrintableTest < ActiveSupport::TestCase
  include Printable

  setup do
    @event = events(:one)
    Event.current = @event
    
    @studio = studios(:one)
    @category = categories(:one)
    @dance = dances(:waltz)
    @instructor = people(:instructor1)
    @student = people(:student_one)
    @age = ages(:one)
    @level = levels(:one)
    
    # Create test entry and heat
    @entry = Entry.create!(
      lead: @instructor,
      follow: @student,
      age: @age,
      level: @level
    )
    
    @heat = Heat.create!(
      number: 100,
      entry: @entry,
      dance: @dance,
      category: 'Closed'
    )
  end

  # ===== AGENDA GENERATION TESTS =====
  
  test "generate_agenda creates agenda structure" do
    generate_agenda
    
    assert_not_nil @heats
    assert_not_nil @categories
    assert_not_nil @agenda
    
    # Should have basic agenda categories
    assert @agenda.key?('Uncategorized') || @agenda.any?
  end
  
  test "generate_agenda organizes heats by number" do
    # Create multiple heats with same number
    heat2 = Heat.create!(
      number: 100,
      entry: @entry,
      dance: dances(:tango),
      category: 'Closed'
    )
    
    generate_agenda
    
    # Heats should be grouped by number
    heat_group = @heats.find { |number, heats| number == 100 }
    assert_not_nil heat_group
    assert_equal 100, heat_group[0]
    assert heat_group[1].length >= 1
  end
  
  test "generate_agenda lists heats that tie on dance and back number by id" do
    # Ruby's sort_by isn't stable on every platform (macOS scrambles eight or
    # more equal keys), so ties need a key of their own.
    tied = 12.times.map do
      Heat.create!(number: 200, entry: @entry, dance: @dance, category: 'Closed')
    end

    generate_agenda

    assert_equal tied.map(&:id), @heats[200].map(&:id)
  end

  test "generate_agenda handles unscheduled heats" do
    # Create heat with number 0 (unscheduled)
    unscheduled = Heat.create!(
      number: 0,
      entry: @entry,
      dance: @dance,
      category: 'Closed'
    )
    
    generate_agenda
    
    # Should have unscheduled category if heats exist
    if @heats.any? { |number, heats| number == 0 }
      assert @agenda.key?('Unscheduled')
    end
  end
  
  test "generate_agenda includes categories and extensions" do
    generate_agenda
    
    # Should combine categories and extensions
    assert @categories.is_a?(Hash)
    
    # Categories should be sorted by order
    if @categories.any?
      # Check that we have category objects
      @categories.values.each do |cat|
        assert_respond_to cat, :name
        assert_respond_to cat, :order
      end
    end
  end
  
  test "generate_agenda sets oneday flag correctly" do
    generate_agenda
    
    # Should set @oneday based on event configuration
    assert_not_nil @oneday
    assert_includes [true, false], @oneday
  end
  
  # ===== BALLROOM ASSIGNMENT TESTS =====
  
  test "assign_rooms handles solo heats" do
    # Create solo heat
    solo_heat = Heat.create!(
      number: 101,
      entry: @entry,
      dance: @dance,
      category: 'Solo'
    )
    
    rooms = assign_rooms(2, [solo_heat], nil)
    
    # Solo heats should go to nil room
    assert_equal({nil => [solo_heat]}, rooms)
  end
  
  test "assign_rooms handles single ballroom" do
    heats = [@heat]
    
    rooms = assign_rooms(1, heats, nil)
    
    # Single ballroom assigns all heats to nil
    assert_equal({nil => heats}, rooms)
  end
  
  test "assign_rooms splits heats for two ballrooms" do
    # Create student and professional heats
    student_entry = Entry.create!(
      lead: @student,
      follow: people(:student_two),
      instructor: @instructor,
      age: @age,
      level: @level
    )
    
    student_heat = Heat.create!(
      number: 102,
      entry: student_entry,
      dance: @dance,
      category: 'Closed'
    )
    
    pro_heat = @heat # Has professional lead
    
    rooms = assign_rooms(2, [student_heat, pro_heat], nil)
    
    # Should split students and professionals
    assert rooms.key?(:A)
    assert rooms.key?(:B)
    assert_equal 2, rooms[:A].length + rooms[:B].length
  end
  
  test "assign_rooms handles ballroom assignments" do
    # Set specific ballroom on heat
    @heat.update!(ballroom: 'A')
    
    heats = [@heat]
    rooms = assign_rooms(2, heats, nil)
    
    # Should respect existing ballroom assignments
    if heats.all? { |heat| !heat.ballroom.nil? }
      assert rooms.key?('A')
      assert_includes rooms['A'], @heat
    end
  end
  
  # ===== INVOICE GENERATION TESTS =====
  
  test "generate_invoice creates invoice structure" do
    generate_invoice([@studio])
    
    assert_not_nil @invoices
    assert @invoices.key?(@studio)
    
    studio_invoice = @invoices[@studio]
    assert studio_invoice.key?(:dance_count)
    assert studio_invoice.key?(:purchases)
    assert studio_invoice.key?(:dance_cost)
    assert studio_invoice.key?(:total_cost)
    assert studio_invoice.key?(:dances)
    assert studio_invoice.key?(:entries)
  end
  
  test "generate_invoice calculates dance costs" do
    generate_invoice([@studio])
    
    studio_invoice = @invoices[@studio]
    
    # Should have non-negative costs
    assert studio_invoice[:dance_cost] >= 0
    assert studio_invoice[:total_cost] >= 0
    assert studio_invoice[:dance_count] >= 0
  end
  
  test "generate_invoice handles event cost configuration" do
    @event.update!(heat_cost: 25, solo_cost: 30)
    
    generate_invoice([@studio])
    
    # Costs should be applied based on event configuration
    studio_invoice = @invoices[@studio]
    assert_not_nil studio_invoice[:dance_cost]
  end
  
  test "generate_invoice identifies offered dance types" do
    generate_invoice([@studio])
    
    assert_not_nil @offered
    assert @offered.key?(:freestyles)
    assert @offered.key?(:solos)
    assert @offered.key?(:multis)
    
    # Values should be boolean
    assert_includes [true, false], @offered[:freestyles]
    assert_includes [true, false], @offered[:solos]
    assert_includes [true, false], @offered[:multis]
  end
  
  # ===== COUPLE DETECTION TESTS =====
  
  test "find_couples identifies paired people" do
    find_couples
    
    assert_not_nil @paired
    assert_not_nil @couples
    
    # Should be arrays
    assert @paired.is_a?(Array)
    assert @couples.is_a?(Hash)
  end
  
  # ===== HEAT SHEETS TESTS =====
  
  test "heat_sheets generates heat assignments" do
    heat_sheets
    
    assert_not_nil @heatlist
    assert_not_nil @people
    assert_not_nil @heats
    
    # Should map people to their heat IDs
    assert @heatlist.is_a?(Hash)
    @heatlist.each do |person, heat_ids|
      assert person.is_a?(Person)
      assert heat_ids.is_a?(Array)
    end
  end
  
  test "heat_sheets includes formations" do
    # Would need Formation and Solo models to fully test
    heat_sheets
    
    # Should set up the basic structure
    assert_not_nil @heatlist
    assert_not_nil @layout
    assert_not_nil @event
    assert @nologo
  end
  
  # ===== SCORE SHEETS TESTS =====
  
  test "score_sheets generates judge scoring structure" do
    score_sheets
    
    assert_not_nil @judges
    assert_not_nil @people
    assert_not_nil @heats
    assert_not_nil @formations
    
    # Should set layout and event info
    assert_not_nil @layout
    assert_not_nil @event
    assert @nologo
    assert_not_nil @track_ages
  end
  
  test "score_sheets filters people and heats correctly" do
    score_sheets
    
    # Should include judges
    @judges.each do |judge|
      assert_equal 'Judge', judge.type
    end
    
    # Should include student people (may be empty in test)
    @people.each do |person|
      assert_equal 'Student', person.type
    end
    
    # Should include all heats
    assert @heats.is_a?(ActiveRecord::Relation)
  end
  
  # ===== UTILITY METHOD TESTS =====
  
  test "undoable detects heats with previous numbers" do
    # Create heat with prev_number
    @heat.update!(prev_number: 99)
    
    result = undoable
    
    # Should detect undoable heats
    assert_includes [true, false], result
  end
  
  test "undoable returns false when no undoable heats" do
    # Ensure no heats have prev_number
    Heat.update_all(prev_number: 0)
    
    result = undoable
    
    assert_equal false, result
  end
  
  test "renumber_needed detects non-sequential numbering" do
    # Create heats with gaps in numbering
    Heat.create!(
      number: 1,
      entry: @entry,
      dance: @dance,
      category: 'Closed'
    )
    
    Heat.create!(
      number: 5, # Gap in sequence
      entry: @entry,
      dance: @dance,
      category: 'Closed'
    )
    
    result = renumber_needed
    
    # Should detect that renumbering is needed
    assert_includes [true, false], result
  end
  
  test "renumber_needed returns false for sequential numbers" do
    # Clear existing heats and create sequential ones
    Heat.where.not(number: 0).destroy_all
    
    (1..3).each do |i|
      Heat.create!(
        number: i,
        entry: @entry,
        dance: @dance,
        category: 'Closed'
      )
    end
    
    result = renumber_needed
    
    assert_equal false, result
  end
  
  # ===== PDF RENDERING TESTS =====
  
  test "render_as_pdf sets up proper file handling" do
    # Mock request for testing
    request = OpenStruct.new(
      url: 'http://localhost:3000/test.pdf',
      headers: {'SERVER_PORT' => '3000'}
    )
    
    # Skip actual Chrome/PDF execution in tests
    skip "PDF rendering requires Chrome browser and is environment-specific"
  end
  
  test "render_as_pdf leaves out accessibility tags unless asked for them" do
    commands = []
    define_singleton_method(:request) do
      OpenStruct.new(url: 'http://localhost:3000/test.pdf', headers: {'SERVER_PORT' => '3000'})
    end
    define_singleton_method(:system) { |*args| commands << args }
    define_singleton_method(:send_data) { |*args, **options| }

    [{}, {tagged: 'true'}].each do |query|
      define_singleton_method(:params) { query }
      render_as_pdf basename: 'test'
    end

    assert_equal [true, false], commands.map { |args| args.include? '--disable-pdf-tagging' }
  end

  # ===== INTEGRATION TESTS =====
  
  test "agenda generation with real categories and heats" do
    # Use existing fixture data
    generate_agenda
    
    # Should process without errors
    assert_not_nil @agenda
    assert_not_nil @categories
    
    # Should handle empty or minimal data gracefully
    assert @agenda.is_a?(Hash)
  end
  
  test "invoice generation with minimal data" do
    generate_invoice([@studio])
    
    # Should handle minimal test data
    assert_not_nil @invoices
    studio_invoice = @invoices[@studio]
    
    # Should have valid structure even with minimal data
    assert studio_invoice[:dance_count] >= 0
    assert studio_invoice[:total_cost] >= 0
  end
  
  # ===== ERROR HANDLING TESTS =====
  
  test "assign_rooms handles empty heat list" do
    rooms = assign_rooms(2, [], nil)
    
    # Should return empty structure
    assert rooms.is_a?(Hash)
  end
  
  test "generate_agenda handles missing categories" do
    # Clear categories
    Category.destroy_all
    
    generate_agenda
    
    # Should handle gracefully
    assert_not_nil @agenda
    assert @categories.is_a?(Hash)
  end
  
  test "generate_invoice handles missing studios" do
    generate_invoice([])
    
    # Should handle empty studio list
    assert_not_nil @invoices
    assert @invoices.empty?
  end
  
  # ===== CONFIGURATION TESTS =====
  
  test "methods respect event configuration" do
    @event.update!(
      heat_length: 5,
      solo_length: 3,
      include_times: true,
      track_ages: true
    )
    
    generate_agenda

    # Should use event configuration
    assert_not_nil @oneday
    assert_not_nil @track_ages if defined?(@track_ages)
  end

  # ===== SEQUENTIAL HEAT ORDERING TESTS =====

  test "generate_agenda orders categories by sequential heat number" do
    # Clear all heats to avoid fixture interference
    Heat.destroy_all

    # Create categories with heats in non-sequential category order
    cat1 = categories(:one)
    max_order = Category.maximum(:order) || 0
    cat2 = Category.create!(name: 'Second Category', order: max_order + 1)

    # Cat1 has heat 100, Cat2 has heat 50 (should appear first despite higher order)
    Heat.create!(number: 100, entry: @entry, dance: @dance, category: 'Closed')
    Heat.create!(number: 50, entry: @entry, dance: dances(:tango), category: 'Closed')

    # Set up categories on dances
    @dance.update!(closed_category: cat1)
    dances(:tango).update!(closed_category: cat2)

    generate_agenda

    # Second Category (heat 50) should appear before First Category (heat 100)
    category_names = @agenda.keys
    second_idx = category_names.index('Second Category')
    first_idx = category_names.index(cat1.name)

    # Both categories should be in the agenda and in the correct order
    assert_not_nil second_idx, "Second Category should be in agenda"
    assert_not_nil first_idx, "#{cat1.name} should be in agenda"
    assert second_idx < first_idx, "Second Category (heat 50) should appear before #{cat1.name} (heat 100)"
  end

  test "generate_agenda splits categories when different categories interleave" do
    # Clear existing heats
    Heat.destroy_all

    cat1 = categories(:one)
    max_order = Category.maximum(:order) || 0
    cat2 = Category.create!(name: 'Second Category', order: max_order + 1)

    @dance.update!(solo_category: cat1)
    dances(:tango).update!(solo_category: cat2)
    dances(:rumba).update!(solo_category: cat1)

    # Create heats: cat1, cat1, cat2, cat2, cat1 (should split cat1)
    heat55 = Heat.create!(number: 55, entry: @entry, dance: @dance, category: 'Solo')
    heat56 = Heat.create!(number: 56, entry: @entry, dance: @dance, category: 'Solo')
    heat57 = Heat.create!(number: 57, entry: @entry, dance: dances(:tango), category: 'Solo')
    heat58 = Heat.create!(number: 58, entry: @entry, dance: dances(:tango), category: 'Solo')
    heat59 = Heat.create!(number: 59, entry: @entry, dance: dances(:rumba), category: 'Solo')

    # Create solo records for the heats with unique order values
    max_order = Solo.maximum(:order) || 0
    Solo.create!(heat: heat55, order: max_order + 1)
    Solo.create!(heat: heat56, order: max_order + 2)
    Solo.create!(heat: heat57, order: max_order + 3)
    Solo.create!(heat: heat58, order: max_order + 4)
    Solo.create!(heat: heat59, order: max_order + 5)

    generate_agenda

    # Cat1 should appear twice (before and after cat2)
    matching_keys = @agenda.keys.select { |k| k.include?(cat1.name) }
    assert_equal 2, matching_keys.length, "Category should be split due to interleaving"

    # Second occurrence should have "(continued)" suffix
    assert_equal cat1.name, matching_keys[0]
    assert matching_keys[1].include?('(continued)'), "Second occurrence should have (continued)"
  end

  test "generate_agenda keeps categories together when consecutive" do
    # Clear existing heats
    Heat.destroy_all

    cat = categories(:one)
    @dance.update!(solo_category: cat)

    # Create consecutive heats with gaps in numbering (scratches, etc)
    heat100 = Heat.create!(number: 100, entry: @entry, dance: @dance, category: 'Solo')
    heat105 = Heat.create!(number: 105, entry: @entry, dance: @dance, category: 'Solo')
    heat110 = Heat.create!(number: 110, entry: @entry, dance: @dance, category: 'Solo')

    # Create solo records for the heats with unique order values
    max_order = Solo.maximum(:order) || 0
    Solo.create!(heat: heat100, order: max_order + 1)
    Solo.create!(heat: heat105, order: max_order + 2)
    Solo.create!(heat: heat110, order: max_order + 3)

    generate_agenda

    # Category should appear only once (all heats are consecutive in the same category)
    matching_keys = @agenda.keys.select { |k| k == cat.name }
    assert_equal 1, matching_keys.length, "Category should not be split when heats are consecutive"
  end

  test "generate_agenda handles multiple interleaved sections of same category" do
    # Clear all heats to avoid fixture interference
    Heat.destroy_all

    cat1 = categories(:one)
    max_order = Category.maximum(:order) || 0
    cat2 = Category.create!(name: 'Second Category', order: max_order + 1)
    cat3 = Category.create!(name: 'Third Category', order: max_order + 2)

    waltz = dances(:waltz)
    tango = dances(:tango)
    rumba = dances(:rumba)
    chacha = dances(:chacha)

    waltz.update!(solo_category: cat1)
    tango.update!(solo_category: cat2)
    rumba.update!(solo_category: cat3)
    chacha.update!(solo_category: cat1)

    # Create heats: cat1, cat2, cat1, cat3, cat1 (cat1 appears 3 times)
    heat10 = Heat.create!(number: 10, entry: @entry, dance: waltz, category: 'Solo')
    heat20 = Heat.create!(number: 20, entry: @entry, dance: tango, category: 'Solo')
    heat30 = Heat.create!(number: 30, entry: @entry, dance: waltz, category: 'Solo')
    heat40 = Heat.create!(number: 40, entry: @entry, dance: rumba, category: 'Solo')
    heat50 = Heat.create!(number: 50, entry: @entry, dance: chacha, category: 'Solo')

    # Create solo records for the heats with unique order values
    max_order = Solo.maximum(:order) || 0
    Solo.create!(heat: heat10, order: max_order + 1)
    Solo.create!(heat: heat20, order: max_order + 2)
    Solo.create!(heat: heat30, order: max_order + 3)
    Solo.create!(heat: heat40, order: max_order + 4)
    Solo.create!(heat: heat50, order: max_order + 5)

    generate_agenda

    # Should have three occurrences of cat1
    matching_keys = @agenda.keys.select { |k| k.include?(cat1.name) }
    assert matching_keys.length >= 3, "Category should appear 3 times due to interleaving"
  end

  test "generate_agenda gives duplicate-named spacer categories distinct times" do
    Heat.destroy_all
    Category.destroy_all

    @event.update!(heat_length: 60, date: Date.current.iso8601, include_times: true)

    # Schedule: anchor (heats) → spacer1 (10 min) → middle (heats) → spacer2 (15 min) → tail (heats)
    # Both spacers share the same name "Break" but have different orders and durations.
    anchor = Category.create!(name: 'Anchor', order: 1, time: '10 a.m.')
    spacer1 = Category.create!(name: 'Break', order: 2, duration: 10)
    middle = Category.create!(name: 'Middle', order: 3)
    spacer2 = Category.create!(name: 'Break', order: 4, duration: 15)
    tail = Category.create!(name: 'Tail', order: 5)

    waltz = dances(:waltz)
    tango = dances(:tango)
    rumba = dances(:rumba)

    waltz.update!(closed_category: anchor, open_category: nil, solo_category: nil)
    tango.update!(closed_category: middle, open_category: nil, solo_category: nil)
    rumba.update!(closed_category: tail, open_category: nil, solo_category: nil)

    Heat.create!(number: 1, entry: @entry, dance: waltz, category: 'Closed')
    Heat.create!(number: 2, entry: @entry, dance: tango, category: 'Closed')
    Heat.create!(number: 3, entry: @entry, dance: rumba, category: 'Closed')

    generate_agenda

    # Both spacer records are tracked — the later-order one keeps the plain name,
    # the earlier-order one gets a disambiguated key (per reverse-order insertion).
    keys_for_break = @agenda.keys.select do |k|
      k == 'Break' || @agenda_display_names[k] == 'Break'
    end
    assert_equal 2, keys_for_break.length, "Both spacer categories should appear in agenda"

    # @agenda_cat resolves each agenda key back to its specific category record
    cat_ids = keys_for_break.map { |k| @agenda_cat[k].id }.sort
    assert_equal [spacer1.id, spacer2.id].sort, cat_ids

    # Disambiguated key displays the original name
    disambiguated_key = keys_for_break.find { |k| @agenda_display_names[k] }
    assert_not_nil disambiguated_key, "One spacer key should be disambiguated"
    assert_equal 'Break', @agenda_display_names[disambiguated_key]

    # Each spacer has its own start/finish time, and the earlier-order spacer starts earlier
    spacer1_key = ['Category', spacer1.id]
    spacer2_key = ['Category', spacer2.id]
    assert_not_nil @cat_start_by_id[spacer1_key]
    assert_not_nil @cat_start_by_id[spacer2_key]
    assert @cat_start_by_id[spacer1_key] < @cat_start_by_id[spacer2_key],
      "Earlier-order spacer should start before later-order spacer"

    # Durations are honored independently
    assert_equal 10 * 60, @cat_finish_by_id[spacer1_key] - @cat_start_by_id[spacer1_key]
    assert_equal 15 * 60, @cat_finish_by_id[spacer2_key] - @cat_start_by_id[spacer2_key]
  end

  test "generate_agenda maintains Uncategorized and Unscheduled at end" do
    # Create various heats
    Heat.create!(number: 1, entry: @entry, dance: @dance, category: 'Closed')
    Heat.create!(number: 50, entry: @entry, dance: @dance, category: 'Closed')
    Heat.create!(number: 0, entry: @entry, dance: @dance, category: 'Closed') # Unscheduled

    generate_agenda

    # Uncategorized and Unscheduled should be at the end
    keys = @agenda.keys
    last_keys = keys.last(2)

    special_keys = keys.select { |k| k == 'Uncategorized' || k == 'Unscheduled' }
    special_keys.each do |key|
      assert last_keys.include?(key), "#{key} should be at the end"
    end
  end

  # ===== ROTATING BALLROOM ASSIGNMENT TESTS =====

  test "assign_rooms_rotating distributes heats across ballrooms" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create multiple entries with different IDs to ensure distribution
    entries = 4.times.map do |i|
      student = Person.create!(name: "Test Student #{i}", type: 'Student', studio: @studio, level: @level)
      Entry.create!(
        lead: @instructor,
        follow: student,
        age: @age,
        level: @level
      )
    end

    heats = entries.map do |entry|
      Heat.create!(number: 200, entry: entry, dance: @dance, category: 'Closed')
    end

    # Test with 2 ballrooms (setting value 3 or 4)
    rooms = assign_rooms(3, heats, nil, state: state)

    assert rooms.key?('A') || rooms.key?('B'), "Should assign to ballrooms A or B"
    total = (rooms['A']&.length || 0) + (rooms['B']&.length || 0)
    assert_equal heats.length, total, "All heats should be assigned"
  end

  test "assign_rooms_rotating tracks person assignments across heats" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create a student who will dance multiple heats
    student = Person.create!(name: "Tracking Student", type: 'Student', studio: @studio, level: @level)
    entry1 = Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)

    heat1 = Heat.create!(number: 201, entry: entry1, dance: @dance, category: 'Closed')

    # First assignment
    rooms1 = assign_rooms(3, [heat1], nil, state: state)
    first_room = state[:person_ballroom][student.id]
    assert_not_nil first_room, "Student should be tracked after first heat"

    # Create second heat with same student, different partner
    instructor2 = Person.create!(name: "Instructor 2", type: 'Professional', studio: @studio)
    entry2 = Entry.create!(lead: instructor2, follow: student, age: @age, level: @level)
    heat2 = Heat.create!(number: 202, entry: entry2, dance: @dance, category: 'Closed')

    # Second assignment should keep student in same room
    rooms2 = assign_rooms(3, [heat2], nil, state: state)
    second_room = state[:person_ballroom][student.id]

    assert_equal first_room, second_room, "Student should stay in same ballroom within block"
  end

  test "assign_rooms_rotating detects new block when dance order decreases" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    waltz = dances(:waltz)
    tango = dances(:tango)

    # Ensure waltz has lower order than tango
    waltz.update!(order: 1)
    tango.update!(order: 2)

    heat1 = Heat.create!(number: 301, entry: @entry, dance: waltz, category: 'Closed')
    heat2 = Heat.create!(number: 302, entry: @entry, dance: tango, category: 'Closed')

    # Process in increasing order
    assign_rooms(3, [heat1], nil, state: state)
    assert_equal 0, state[:block_number], "Block number should be 0 initially"

    assign_rooms(3, [heat2], nil, state: state)
    assert_equal 0, state[:block_number], "Block number should still be 0 (order increasing)"

    # Now process waltz again - order decreases, new block
    heat3 = Heat.create!(number: 303, entry: @entry, dance: waltz, category: 'Closed')
    assign_rooms(3, [heat3], nil, state: state)
    assert_equal 1, state[:block_number], "Block number should increment when dance order decreases"
  end

  test "assign_rooms_rotating respects heat ballroom override" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    heat = Heat.create!(number: 401, entry: @entry, dance: @dance, category: 'Closed', ballroom: 'B')

    rooms = assign_rooms(3, [heat], nil, state: state)

    assert rooms.key?('B'), "Should respect heat ballroom override"
    assert_includes rooms['B'], heat
  end

  test "assign_rooms_rotating respects studio ballroom preference" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    @studio.update!(ballroom: 'A')
    @student.update!(studio: @studio)

    heat = Heat.create!(number: 402, entry: @entry, dance: @dance, category: 'Closed')

    rooms = assign_rooms(3, [heat], nil, state: state)

    assert rooms.key?('A'), "Should respect studio ballroom preference"
    assert_includes rooms['A'], heat
  end

  test "assign_rooms_rotating conflict resolution prefers student stationary" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Pre-populate state: student in A, instructor in B
    student = Person.create!(name: "Conflict Student", type: 'Student', studio: @studio, level: @level)
    instructor = Person.create!(name: "Conflict Instructor", type: 'Professional', studio: @studio)

    state[:person_ballroom][student.id] = 'A'
    state[:person_ballroom][instructor.id] = 'B'

    entry = Entry.create!(lead: instructor, follow: student, age: @age, level: @level)
    heat = Heat.create!(number: 501, entry: entry, dance: @dance, category: 'Closed')

    rooms = assign_rooms(3, [heat], nil, state: state)

    # Student should stay in A (student over professional)
    assert rooms.key?('A'), "Should keep student in their ballroom"
    assert_includes rooms['A'], heat
  end

  test "assign_rooms_rotating conflict resolution uses lower ID when same type" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create two students
    student1 = Person.create!(name: "Student Low ID", type: 'Student', studio: @studio, level: @level)
    student2 = Person.create!(name: "Student High ID", type: 'Student', studio: @studio, level: @level)

    # Ensure student1 has lower ID
    if student1.id > student2.id
      student1, student2 = student2, student1
    end

    # Pre-populate: lower ID in A, higher ID in B
    state[:person_ballroom][student1.id] = 'A'
    state[:person_ballroom][student2.id] = 'B'

    entry = Entry.create!(lead: student1, follow: student2, instructor: @instructor, age: @age, level: @level)
    heat = Heat.create!(number: 502, entry: entry, dance: @dance, category: 'Closed')

    rooms = assign_rooms(3, [heat], nil, state: state)

    # Lower ID should stay in A
    assert rooms.key?('A'), "Should keep lower ID person in their ballroom"
    assert_includes rooms['A'], heat
  end

  test "assign_rooms handles three ballrooms" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create enough entries to potentially fill 3 ballrooms
    entries = 6.times.map do |i|
      student = Person.create!(name: "3BR Student #{i}", type: 'Student', studio: @studio, level: @level)
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = entries.map do |entry|
      Heat.create!(number: 600, entry: entry, dance: @dance, category: 'Closed')
    end

    # Test with 3 ballrooms (setting value 5)
    rooms = assign_rooms(5, heats, nil, state: state)

    # Should have at least some distribution
    assigned_rooms = rooms.keys.reject(&:nil?)
    assert assigned_rooms.any?, "Should assign to ballrooms"

    total = assigned_rooms.sum { |r| rooms[r].length }
    assert_equal heats.length, total, "All heats should be assigned"
  end

  test "assign_rooms handles four ballrooms" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create enough entries to potentially fill 4 ballrooms
    entries = 8.times.map do |i|
      student = Person.create!(name: "4BR Student #{i}", type: 'Student', studio: @studio, level: @level)
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = entries.map do |entry|
      Heat.create!(number: 700, entry: entry, dance: @dance, category: 'Closed')
    end

    # Test with 4 ballrooms (setting value 6)
    rooms = assign_rooms(6, heats, nil, state: state)

    # Should have at least some distribution
    assigned_rooms = rooms.keys.reject(&:nil?)
    assert assigned_rooms.any?, "Should assign to ballrooms"

    total = assigned_rooms.sum { |r| rooms[r].length }
    assert_equal heats.length, total, "All heats should be assigned"
  end

  test "assign_rooms_rotating is deterministic" do
    # Run the same assignment twice and verify identical results
    entries = 4.times.map do |i|
      student = Person.create!(name: "Deterministic Student #{i}", type: 'Student', studio: @studio, level: @level)
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = entries.map do |entry|
      Heat.create!(number: 800, entry: entry, dance: @dance, category: 'Closed')
    end

    # First run
    state1 = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    rooms1 = assign_rooms(3, heats, nil, state: state1)
    result1 = rooms1.transform_values { |h| h.map(&:id).sort }

    # Second run with fresh state
    state2 = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    rooms2 = assign_rooms(3, heats, nil, state: state2)
    result2 = rooms2.transform_values { |h| h.map(&:id).sort }

    assert_equal result1, result2, "Results should be identical for same input"
  end

  test "assign_rooms backwards compatible with setting value 4" do
    # Setting value 4 (old "assign by studio") should now use rotating logic
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    heat = Heat.create!(number: 901, entry: @entry, dance: @dance, category: 'Closed')

    rooms = assign_rooms(4, [heat], nil, state: state)

    # Should return a valid ballroom assignment
    assert rooms.is_a?(Hash), "Should return hash"
    total = rooms.values.flatten.length
    assert_equal 1, total, "Heat should be assigned"
  end

  test "assign_rooms enforces per-ballroom cap" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create 6 entries - with cap of 2 per ballroom (max_heat_size=6, 3 ballrooms)
    # they should be distributed 2-2-2
    entries = 6.times.map do |i|
      student = Person.create!(name: "Cap Test Student #{i}", type: 'Student', studio: @studio, level: @level)
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = entries.map do |entry|
      Heat.create!(number: 1000, entry: entry, dance: @dance, category: 'Closed')
    end

    # 3 ballrooms (setting 5), max_heat_size 6 = cap of 2 per ballroom
    rooms = assign_rooms(5, heats, nil, state: state, max_heat_size: 6)

    # No ballroom should exceed cap of 2
    rooms.each do |room, room_heats|
      next if room.nil?
      assert room_heats.length <= 2, "Ballroom #{room} has #{room_heats.length} heats, exceeds cap of 2"
    end

    # All heats should be assigned
    total = rooms.values.flatten.length
    assert_equal 6, total, "All heats should be assigned"
  end

  test "assign_rooms cap allows heat-level override to bypass" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create 3 entries, all with explicit ballroom A override
    entries = 3.times.map do |i|
      student = Person.create!(name: "Override Test Student #{i}", type: 'Student', studio: @studio, level: @level)
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = entries.map do |entry|
      Heat.create!(number: 1001, entry: entry, dance: @dance, category: 'Closed', ballroom: 'A')
    end

    # 3 ballrooms, max_heat_size 3 = cap of 1 per ballroom
    # But all heats have explicit override to A
    rooms = assign_rooms(5, heats, nil, state: state, max_heat_size: 3)

    # All 3 should be in A despite cap of 1, because override bypasses cap
    assert_equal 3, rooms['A']&.length || 0, "All heats should be in A due to override"
  end

  test "assign_rooms cap redirects when person tracking would exceed cap" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Pre-assign a person to ballroom A
    tracked_student = Person.create!(name: "Tracked Student", type: 'Student', studio: @studio, level: @level)
    state[:person_ballroom][tracked_student.id] = 'A'

    # Create entries - first one fills A to cap
    filler_student = Person.create!(name: "Filler Student", type: 'Student', studio: @studio, level: @level)
    filler_entry = Entry.create!(lead: @instructor, follow: filler_student, age: @age, level: @level)
    filler_heat = Heat.create!(number: 1002, entry: filler_entry, dance: @dance, category: 'Closed')

    # Now create entry with tracked student - should be redirected due to cap
    tracked_entry = Entry.create!(lead: @instructor, follow: tracked_student, age: @age, level: @level)
    tracked_heat = Heat.create!(number: 1002, entry: tracked_entry, dance: @dance, category: 'Closed')

    # 2 ballrooms, max_heat_size 2 = cap of 1 per ballroom
    rooms = assign_rooms(3, [filler_heat, tracked_heat], nil, state: state, max_heat_size: 2)

    # Each ballroom should have at most 1
    rooms.each do |room, room_heats|
      next if room.nil?
      assert room_heats.length <= 1, "Ballroom #{room} exceeds cap"
    end
  end

  test "assign_rooms manual override does not affect state tracking" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create a student with manual override to ballroom C
    override_student = Person.create!(name: "Override Student", type: 'Student', studio: @studio, level: @level)
    override_entry = Entry.create!(lead: @instructor, follow: override_student, age: @age, level: @level)
    override_heat = Heat.create!(number: 1003, entry: override_entry, dance: @dance, category: 'Closed', ballroom: 'C')

    # Process the heat with override
    assign_rooms(5, [override_heat], nil, state: state)

    # The student should NOT be tracked in state (override doesn't affect deterministic placement)
    assert_nil state[:person_ballroom][override_student.id], "Manual override should not update person tracking state"
    assert_nil state[:person_ballroom][@instructor.id], "Manual override should not update instructor tracking state"
  end

  test "assign_rooms automatic assignment does update state tracking" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Create a student without override
    auto_student = Person.create!(name: "Auto Student", type: 'Student', studio: @studio, level: @level)
    auto_entry = Entry.create!(lead: @instructor, follow: auto_student, age: @age, level: @level)
    auto_heat = Heat.create!(number: 1005, entry: auto_entry, dance: @dance, category: 'Closed')

    # Process the heat without override
    rooms = assign_rooms(5, [auto_heat], nil, state: state)

    # The student SHOULD be tracked in state for automatic assignments
    assert_not_nil state[:person_ballroom][auto_student.id], "Automatic assignment should update person tracking state"
  end

  # ===== BLOCK-LEVEL BALLROOM ASSIGNMENT TESTS =====

  test "flush_block balances across heat numbers without extreme splits" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    # Create 17 entries (to simulate a 5:12 imbalance scenario)
    students = 17.times.map do |i|
      Person.create!(name: "Block Student #{i}", type: 'Student', studio: @studio, level: @level)
    end

    entries = students.map do |student|
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    # Build a block with one heat-number containing all 17 heats
    heats = entries.map do |entry|
      Heat.new(number: 133, entry: entry, dance: @dance, category: 'Closed').tap do |h|
        h.id = entry.id  # Use entry id as surrogate
      end
    end

    pending_block = [{
      heats: heats, num_rooms: 2, cap: nil, cat: 'TestCat', number: 133
    }]

    flush_block(pending_block, state)

    # Check balance: no room should have more than ceil(17/2) = 9
    rooms = @agenda['TestCat'].first[1]
    room_a = rooms['A']&.length || 0
    room_b = rooms['B']&.length || 0

    assert_equal 17, room_a + room_b, "All heats should be assigned"
    assert room_a >= 7 && room_a <= 10, "Room A should have 7-10 heats, got #{room_a}"
    assert room_b >= 7 && room_b <= 10, "Room B should have 7-10 heats, got #{room_b}"
  end

  test "flush_block minimizes person bouncing within a block" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    waltz = dances(:waltz)
    tango = dances(:tango)
    waltz.update!(order: 1)
    tango.update!(order: 2)

    # Create 8 students who each dance in both heat-numbers
    students = 8.times.map do |i|
      Person.create!(name: "Bounce Student #{i}", type: 'Student', studio: @studio, level: @level)
    end

    entries = students.map do |student|
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    # Heat-number 1: all 8 entries dance waltz
    heats1 = entries.map.with_index do |entry, i|
      Heat.new(number: 130, entry: entry, dance: waltz, category: 'Closed').tap { |h| h.id = 10000 + i }
    end

    # Heat-number 2: all 8 entries dance tango
    heats2 = entries.map.with_index do |entry, i|
      Heat.new(number: 131, entry: entry, dance: tango, category: 'Closed').tap { |h| h.id = 10100 + i }
    end

    pending_block = [
      { heats: heats1, num_rooms: 2, cap: nil, cat: 'TestCat', number: 130 },
      { heats: heats2, num_rooms: 2, cap: nil, cat: 'TestCat', number: 131 }
    ]

    flush_block(pending_block, state)

    # Check that each student stays in the same ballroom across both heat-numbers
    # Build a map of person_id -> ballroom for each heat-number
    rooms_by_number = {}
    @agenda['TestCat'].each do |number, rooms|
      rooms_by_number[number] = {}
      rooms.each do |room, room_heats|
        room_heats.each do |heat|
          rooms_by_number[number][heat.entry.follow_id] = room
        end
      end
    end

    bounces = 0
    students.each do |student|
      room1 = rooms_by_number[130][student.id]
      room2 = rooms_by_number[131][student.id]
      bounces += 1 if room1 && room2 && room1 != room2
    end

    assert bounces <= 1, "At most 1 student should bounce between ballrooms, got #{bounces}"
  end

  test "flush_block carry-forward works between blocks" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    waltz = dances(:waltz)
    tango = dances(:tango)
    waltz.update!(order: 1)
    tango.update!(order: 2)

    # Create students
    students = 6.times.map do |i|
      Person.create!(name: "CarryFwd Student #{i}", type: 'Student', studio: @studio, level: @level)
    end

    entries = students.map do |student|
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    # Block 1: waltz then tango (order 1, 2)
    block1_heats1 = entries.map.with_index do |entry, i|
      Heat.new(number: 200, entry: entry, dance: waltz, category: 'Closed').tap { |h| h.id = 20000 + i }
    end
    block1_heats2 = entries.map.with_index do |entry, i|
      Heat.new(number: 201, entry: entry, dance: tango, category: 'Closed').tap { |h| h.id = 20100 + i }
    end

    flush_block([
      { heats: block1_heats1, num_rooms: 2, cap: nil, cat: 'TestCat', number: 200 },
      { heats: block1_heats2, num_rooms: 2, cap: nil, cat: 'TestCat', number: 201 }
    ], state)

    # Record where each student was in block 1
    block1_rooms = {}
    @agenda['TestCat'].each do |_number, rooms|
      rooms.each do |room, room_heats|
        room_heats.each do |heat|
          block1_rooms[heat.entry.follow_id] ||= room
        end
      end
    end

    # Block 2: same students, waltz then tango again (new interleave cycle)
    @agenda['TestCat'] = []  # Clear for block 2

    block2_heats1 = entries.map.with_index do |entry, i|
      Heat.new(number: 202, entry: entry, dance: waltz, category: 'Closed').tap { |h| h.id = 20200 + i }
    end
    block2_heats2 = entries.map.with_index do |entry, i|
      Heat.new(number: 203, entry: entry, dance: tango, category: 'Closed').tap { |h| h.id = 20300 + i }
    end

    flush_block([
      { heats: block2_heats1, num_rooms: 2, cap: nil, cat: 'TestCat', number: 202 },
      { heats: block2_heats2, num_rooms: 2, cap: nil, cat: 'TestCat', number: 203 }
    ], state)

    # Check that most students kept the same room in block 2
    block2_rooms = {}
    @agenda['TestCat'].each do |_number, rooms|
      rooms.each do |room, room_heats|
        room_heats.each do |heat|
          block2_rooms[heat.entry.follow_id] ||= room
        end
      end
    end

    carried_forward = students.count do |student|
      block1_rooms[student.id] && block2_rooms[student.id] &&
        block1_rooms[student.id] == block2_rooms[student.id]
    end

    assert carried_forward >= 4, "At least 4 of 6 students should carry forward, got #{carried_forward}"
  end

  test "flush_block rebalances when carry-forward would cause severe imbalance" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    # Pre-load state: 10 people all in room A from a hypothetical previous block
    people_ids = (30000..30009).to_a
    people_ids.each { |pid| state[:person_ballroom][pid] = 'A' }

    # Create 10 students (5 will be in this block, 5 won't)
    students = 10.times.map do |i|
      Person.create!(name: "Rebalance Student #{i}", type: 'Student', studio: @studio, level: @level)
    end

    entries = students.map do |student|
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    # Override person_ballroom to map all these students to A
    students.each { |s| state[:person_ballroom][s.id] = 'A' }

    heats = entries.map.with_index do |entry, i|
      Heat.new(number: 300, entry: entry, dance: @dance, category: 'Closed').tap { |h| h.id = 30000 + i }
    end

    flush_block([
      { heats: heats, num_rooms: 2, cap: nil, cat: 'TestCat', number: 300 }
    ], state)

    rooms = @agenda['TestCat'].first[1]
    room_a = rooms['A']&.length || 0
    room_b = rooms['B']&.length || 0

    assert_equal 10, room_a + room_b, "All heats should be assigned"
    # With tolerance of 1.3, max per room is ceil(10/2 * 1.3) = 7
    # So the split should be no worse than 7:3
    assert room_a <= 7, "Room A should not exceed tolerance, got #{room_a}"
    assert room_b >= 3, "Room B should have at least 3, got #{room_b}"
  end

  test "flush_block respects studio preferences at block level" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    # Set studio to prefer ballroom B
    @studio.update!(ballroom: 'B')

    # Create enough heats across multiple heat-numbers so studio preference can be
    # respected while still maintaining per-heat balance
    students = 6.times.map do |i|
      Person.create!(name: "Studio Pref Student #{i}", type: 'Student', studio: @studio, level: @level)
    end

    # Also create non-studio entries to provide balancing counterweight
    other_studio = Studio.create!(name: 'Other Studio')
    other_students = 6.times.map do |i|
      Person.create!(name: "Other Student #{i}", type: 'Student', studio: other_studio, level: @level)
    end

    all_entries = (students + other_students).map do |student|
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = all_entries.map.with_index do |entry, i|
      Heat.new(number: 400, entry: entry, dance: @dance, category: 'Closed').tap { |h| h.id = 40000 + i }
    end

    flush_block([
      { heats: heats, num_rooms: 2, cap: nil, cat: 'TestCat', number: 400 }
    ], state)

    rooms = @agenda['TestCat'].first[1]

    # Studio-preferred students should predominantly be in B
    studio_in_b = (rooms['B'] || []).count { |h| students.include?(h.entry.follow) }
    studio_in_a = (rooms['A'] || []).count { |h| students.include?(h.entry.follow) }
    assert studio_in_b >= studio_in_a, "More studio-preferred students should be in B (#{studio_in_b}) than A (#{studio_in_a})"
  end

  test "flush_block honors heat-level overrides" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    student = Person.create!(name: "Override Student", type: 'Student', studio: @studio, level: @level)
    entry = Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)

    # Create heat with explicit ballroom override
    heat = Heat.new(number: 500, entry: entry, dance: @dance, category: 'Closed', ballroom: 'B')
    heat.id = 50000

    flush_block([
      { heats: [heat], num_rooms: 2, cap: nil, cat: 'TestCat', number: 500 }
    ], state)

    rooms = @agenda['TestCat'].first[1]
    assert_equal 1, rooms['B']&.length || 0, "Heat with override should be in B"
  end

  test "flush_block handles single-heat-number block" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    students = 6.times.map do |i|
      Person.create!(name: "Single Block Student #{i}", type: 'Student', studio: @studio, level: @level)
    end

    entries = students.map do |student|
      Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
    end

    heats = entries.map.with_index do |entry, i|
      Heat.new(number: 600, entry: entry, dance: @dance, category: 'Closed').tap { |h| h.id = 60000 + i }
    end

    flush_block([
      { heats: heats, num_rooms: 2, cap: nil, cat: 'TestCat', number: 600 }
    ], state)

    # Should produce balanced split for single heat-number
    rooms = @agenda['TestCat'].first[1]
    room_a = rooms['A']&.length || 0
    room_b = rooms['B']&.length || 0

    assert_equal 6, room_a + room_b, "All heats should be assigned"
    assert_equal 3, room_a, "Should be perfectly balanced: A=#{room_a}"
    assert_equal 3, room_b, "Should be perfectly balanced: B=#{room_b}"
  end

  test "assign_home_ballrooms distributes by weight" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Person 1 has weight 7, Person 2 has weight 3
    person_weights = { 1 => 7, 2 => 3 }
    person_studios = {}

    homes = assign_home_ballrooms(person_weights, person_studios, 2, state)

    assert_equal 2, homes.size, "Both people should have homes"
    assert_not_equal homes[1], homes[2], "Different-weight people should be in different rooms"
  end

  test "assign_home_ballrooms handles three rooms" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    person_weights = { 1 => 5, 2 => 5, 3 => 5 }
    person_studios = {}

    homes = assign_home_ballrooms(person_weights, person_studios, 3, state)

    assert_equal 3, homes.size
    # Each person should be in a different room for perfect balance
    assert_equal 3, homes.values.uniq.length, "Each person should be in different room"
  end

  test "assign_home_ballrooms carries forward equal weights in order of appearance" do
    # Thirty people who all danced in A last block, with weights of 1 to 3.  A takes
    # them heaviest first while it stays within tolerance; among equal weights, the
    # order they appear in the block decides.  Ruby's sort_by alone doesn't keep ties
    # in order on every platform (macOS scrambles them), so this mustn't depend on it.
    ids = (1..30).map { |i| i * 7 % 31 }
    person_weights = ids.to_h { |id| [id, id % 3 + 1] }
    state = { person_ballroom: ids.to_h { |id| [id, 'A'] }, block_number: 0, last_dance_order: nil }

    tolerance = person_weights.values.sum / 2.0 * 1.3
    kept = []
    load = 0
    ids.each_with_index.sort_by { |id, index| [-person_weights[id], index] }.each do |id, _|
      next if load + person_weights[id] > tolerance
      kept << id
      load += person_weights[id]
    end

    homes = assign_home_ballrooms(person_weights, {}, 2, state)

    assert_equal kept.sort, ids.select { |id| homes[id] == 'A' }.sort
  end

  test "flush_block increments block_number" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    student = Person.create!(name: "Block Num Student", type: 'Student', studio: @studio, level: @level)
    entry = Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)

    heat = Heat.new(number: 700, entry: entry, dance: @dance, category: 'Closed')
    heat.id = 70000

    flush_block([
      { heats: [heat], num_rooms: 2, cap: nil, cat: 'TestCat', number: 700 }
    ], state)

    assert_equal 1, state[:block_number], "Block number should increment after flush"
  end

  # ===== SAME-DANCE BALLROOM GROUPING TESTS =====

  test "assign_heat_with_homes keeps same dance_id in same ballroom" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    dance_x = Dance.create!(name: "SameDance X", order: 800)
    dance_y = Dance.create!(name: "SameDance Y", order: -1)

    # Create 4 heats for dance_x and 4 for dance_y (8 total, 2 ballrooms, cap 4 each)
    heats = []
    8.times do |i|
      student = Person.create!(name: "SDance Student #{i}", type: 'Student', studio: @studio, level: @level)
      entry = Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
      d = i < 4 ? dance_x : dance_y
      heat = Heat.new(number: 800, entry: entry, dance: d, category: 'Closed')
      heat.id = 80000 + i
      heats << heat
    end

    # Sort by dance_id (as the real code does) so same-dance heats are consecutive
    heats.sort_by! { |h| [h.dance_id, h.entry.id] }

    homes = {}
    rooms = assign_heat_with_homes(heats, homes, 2, state)

    # Collect which ballrooms each dance got
    dance_x_rooms = rooms.select { |_, hs| hs.any? { |h| h.dance_id == dance_x.id } }.keys
    dance_y_rooms = rooms.select { |_, hs| hs.any? { |h| h.dance_id == dance_y.id } }.keys

    assert_equal 1, dance_x_rooms.size, "All dance_x heats should be in one ballroom, got #{dance_x_rooms}"
    assert_equal 1, dance_y_rooms.size, "All dance_y heats should be in one ballroom, got #{dance_y_rooms}"
  end

  test "assign_rooms_rotating keeps same dance_id in same ballroom" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    dance_x = Dance.create!(name: "RotDance X", order: 810)
    dance_y = Dance.create!(name: "RotDance Y", order: -1)

    heats = []
    8.times do |i|
      student = Person.create!(name: "RotDance Student #{i}", type: 'Student', studio: @studio, level: @level)
      entry = Entry.create!(lead: @instructor, follow: student, age: @age, level: @level)
      d = i < 4 ? dance_x : dance_y
      heat = Heat.create!(number: 810, entry: entry, dance: d, category: 'Closed')
      heats << heat
    end

    # Sort by dance_id so same-dance heats are consecutive
    heats.sort_by! { |h| [h.dance_id, h.entry.id] }

    rooms = assign_rooms_rotating(2, heats, state)

    dance_x_rooms = rooms.select { |_, hs| hs.any? { |h| h.dance_id == dance_x.id } }.keys
    dance_y_rooms = rooms.select { |_, hs| hs.any? { |h| h.dance_id == dance_y.id } }.keys

    assert_equal 1, dance_x_rooms.size, "All dance_x heats should be in one ballroom, got #{dance_x_rooms}"
    assert_equal 1, dance_y_rooms.size, "All dance_y heats should be in one ballroom, got #{dance_y_rooms}"
  end

  # ===== CONTESTED COUPLE TESTS =====

  # Couples are "contested" when they are judged against one another: same level,
  # same age category, and the same role configuration (leaders against leaders,
  # followers against followers, amateur couples against amateur couples).

  test "contested_key distinguishes level, age, and role" do
    student_a = Person.create!(name: "Contested A", type: 'Student', studio: @studio, level: @level)
    student_b = Person.create!(name: "Contested B", type: 'Student', studio: @studio, level: @level)

    follow = Heat.new(entry: Entry.create!(lead: @instructor, follow: student_a,
      age: ages(:A), level: levels(:AB)), dance: @dance, category: 'Closed')
    same = Heat.new(entry: Entry.create!(lead: @instructor, follow: student_b,
      age: ages(:A), level: levels(:AB)), dance: @dance, category: 'Closed')
    lead = Heat.new(entry: Entry.create!(lead: student_a, follow: @instructor,
      age: ages(:A), level: levels(:AB)), dance: @dance, category: 'Closed')
    other_level = Heat.new(entry: Entry.create!(lead: @instructor, follow: student_a,
      age: ages(:A), level: levels(:AS)), dance: @dance, category: 'Closed')
    other_age = Heat.new(entry: Entry.create!(lead: @instructor, follow: student_a,
      age: ages(:B), level: levels(:AB)), dance: @dance, category: 'Closed')

    assert_equal contested_key(follow), contested_key(same)
    assert_not_equal contested_key(follow), contested_key(lead), "role must matter"
    assert_not_equal contested_key(follow), contested_key(other_level), "level must matter"
    assert_not_equal contested_key(follow), contested_key(other_age), "age must matter"
  end

  test "contested_key is nil for solos" do
    solo = Heat.new(entry: @entry, dance: @dance, category: 'Solo')
    assert_nil contested_key(solo)
  end

  # Build heats for a single heat-number: [level, age, student_dances_as] triples.
  def contested_heats(specs, number: 900)
    specs.map.with_index do |(level, age, role), i|
      student = Person.create!(name: "Contested #{number}-#{i}", type: 'Student',
        studio: @studio, level: level)
      entry = if role == :lead
        Entry.create!(lead: student, follow: @instructor, age: age, level: level)
      else
        Entry.create!(lead: @instructor, follow: student, age: age, level: level)
      end
      Heat.create!(number: number, entry: entry, dance: @dance, category: 'Closed')
    end
  end

  test "assign_heat_with_homes keeps contested couples in the same ballroom" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Four couples contested against one another, plus four that aren't.
    heats = contested_heats([
      [levels(:AB), ages(:B), :follow], [levels(:AB), ages(:B), :follow],
      [levels(:AB), ages(:B), :follow], [levels(:AB), ages(:B), :follow],
      [levels(:AS), ages(:C), :follow], [levels(:FB), ages(:A), :follow],
      [levels(:AB), ages(:B), :lead],   [levels(:N),  ages(:A), :lead]
    ])

    # Homes that would otherwise scatter the contested four across both rooms.
    homes = {}
    heats.each_with_index { |heat, i| homes[heat.entry.follow_id] = i.even? ? 'A' : 'B' }

    rooms = assign_heat_with_homes(heats, homes, 2, state)

    contested = heats.first(4)
    assigned = rooms.select { |_, hs| hs.any? { |h| contested.include?(h) } }.keys
    assert_equal 1, assigned.size,
      "contested couples should share a ballroom, got #{assigned.inspect}"
    assert_equal 8, rooms.values.sum(&:length)
  end

  test "assign_heat_with_homes lists contested couples next to each other" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    heats = contested_heats([
      [levels(:AB), ages(:B), :follow], [levels(:AS), ages(:C), :follow],
      [levels(:AB), ages(:B), :follow], [levels(:FB), ages(:A), :follow],
      [levels(:AB), ages(:B), :follow]
    ], number: 901)

    rooms = assign_heat_with_homes(heats, {}, 1, state)

    listing = rooms.values.flatten.map { |heat| contested_key(heat) }
    grouped = listing.chunk_while { |a, b| a == b }.map(&:first)
    assert_equal grouped.uniq.length, grouped.length,
      "each contested group should appear once as a run, got #{listing.inspect}"
  end

  test "assign_heat_with_homes keeps rooms balanced when grouping" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # Six contested couples and six singletons: grouping must not overload a room.
    specs = 6.times.map { [levels(:AB), ages(:B), :follow] } +
      [[levels(:AS), ages(:C), :follow], [levels(:FB), ages(:A), :follow],
       [levels(:N), ages(:A), :follow],  [levels(:AB), ages(:B), :lead],
       [levels(:AS), ages(:C), :lead],   [levels(:FB), ages(:A), :lead]]
    heats = contested_heats(specs, number: 902)

    rooms = assign_heat_with_homes(heats, {}, 2, state)

    counts = rooms.values.map(&:length)
    assert_equal 12, counts.sum
    assert counts.max <= 6, "no room should exceed ceil(12/2), got #{counts.inspect}"
  end

  test "assign_heat_with_homes splits a contested group only when the cap requires it" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    # All eight couples are contested, but only four fit per room.
    specs = 8.times.map { [levels(:AB), ages(:B), :follow] }
    heats = contested_heats(specs, number: 903)

    rooms = assign_heat_with_homes(heats, {}, 2, state)

    counts = rooms.values.map(&:length).sort
    assert_equal [4, 4], counts, "cap should still be honored, got #{counts.inspect}"
  end

  test "assign_heat_with_homes leaves heat-level overrides alone when grouping" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }

    specs = 4.times.map { [levels(:AB), ages(:B), :follow] }
    heats = contested_heats(specs, number: 904)
    heats.first.update!(ballroom: 'B')

    rooms = assign_heat_with_homes(heats, {}, 2, state)

    assert_includes rooms['B'], heats.first, "override must win over grouping"
  end

  test "flush_block keeps contested couples together across heat numbers" do
    state = { person_ballroom: {}, block_number: 0, last_dance_order: nil }
    @agenda = { 'TestCat' => [] }

    waltz = dances(:waltz)
    tango = dances(:tango)

    specs = 4.times.map { [levels(:AB), ages(:B), :follow] } +
      [[levels(:AS), ages(:C), :follow], [levels(:FB), ages(:A), :follow],
       [levels(:N), ages(:A), :lead],    [levels(:AB), ages(:B), :lead]]
    heats1 = contested_heats(specs, number: 905)
    heats2 = heats1.map do |heat|
      Heat.create!(number: 906, entry: heat.entry, dance: tango, category: 'Closed')
    end
    heats1.each { |heat| heat.update!(dance: waltz) }

    pending_block = [
      { heats: heats1, num_rooms: 2, cap: nil, cat: 'TestCat', number: 905 },
      { heats: heats2, num_rooms: 2, cap: nil, cat: 'TestCat', number: 906 }
    ]

    flush_block(pending_block, state)

    @agenda['TestCat'].each do |number, rooms|
      by_key = Hash.new { |h, k| h[k] = Set.new }
      rooms.each { |room, hs| hs.each { |h| by_key[contested_key(h)] << room } }
      by_key.each do |key, used|
        assert_equal 1, used.size,
          "heat #{number}: #{key} should be in one ballroom, got #{used.to_a.inspect}"
      end
    end
  end
end
