require 'test_helper'

# Who is seated where, by hand and by the buttons that seat everybody.
class TableSeatingTest < ActionDispatch::IntegrationTest
  setup do
    @event = events(:one)
    Event.current = @event
    @option = billables(:two)
    @studio = Studio.create!(name: 'Seated Together')
    PersonOption.delete_all
    Table.destroy_all
  end

  def guests(count, studio: @studio, **more)
    count.times.map { |i| Person.create!(name: format('Guest %02d, %s', i, studio.name), type: 'Guest', studio: studio, **more) }
  end

  def table(number, **more) = Table.create!(number: number, **more)

  def choose(person, **more) = PersonOption.create!(person: person, option: @option, **more)

  test "nobody is not given a seat" do
    nobody = Person.find_by(id: 0) || Person.create!(id: 0, name: 'Nobody', type: 'Placeholder', studio: Studio.find_or_create_by!(id: 0) { |s| s.name = 'Event Staff' })
    [assign_tables_url, pack_tables_url].each do |url|
      post url
      assert_redirected_to tables_url
      assert_nil nobody.reload.table_id, url
      assert_empty Person.where(table_id: nil).where.not(id: 0), url
    end

    choose(nobody)
    choose(guests(1).first)
    [assign_tables_url(option_id: @option.id), pack_tables_url(option_id: @option.id)].each do |url|
      post url
      assert_equal 1, Table.find_by(option: @option).person_options.count, url
    end

    # Some events have made a judge or a DJ of it
    nobody.update_columns(name: 'Spins, Disc', type: 'DJ')
    post assign_tables_url
    assert nobody.reload.table_id
  end

  test "a studio, with its pairs, that needs more tables than fit in a row" do
    @event.update!(table_size: 2)
    other = Studio.create!(name: 'Pair of It')
    third = Studio.create!(name: 'Another Pair')
    [other, third].each { |studio| StudioPair.create!(studio1: @studio, studio2: studio) }
    guests(17)
    guests(6, studio: other)
    guests(2, studio: third)
    table(99, row: 0, col: 3, locked: true)
    [assign_tables_url, pack_tables_url].each do |url|
      post url
      assert_redirected_to tables_url
      assert_empty Table.where(col: ...0).or(Table.where(col: 8..)), url
      assert_equal Table.count, Table.distinct.pluck(:row, :col).size, url
      assert_empty Person.where(table_id: nil).where.not(id: 0), url
    end
  end

  test "packing ends when a studio is larger than a table that seats one or two" do
    guests(3)
    [1, 2].each do |size|
      @event.update!(table_size: size)
      Timeout.timeout(20) { post pack_tables_url }
      assert_redirected_to tables_url
      assert_equal [size], (Table.all.map { |table| table.people.count }.uniq - [1]).presence || [1]
      assert_empty Person.where(table_id: nil).where.not(id: 0)
    end
  end

  test "people whose record is no longer valid can be seated" do
    first, second = guests(2)
    second.update_columns(name: first.name)
    post assign_tables_url
    assert_redirected_to tables_url
    assert second.reload.table_id

    here = table(50)
    post move_person_tables_url, params: { source: "person-#{second.id}", target: "table-#{here.id}" }
    assert_response :success
    assert_equal here, second.reload.table
    assert_operator second.updated_at, :>, 1.minute.ago

    Person.where(studio: @studio).update_all(table_id: nil)
    patch table_url(here), params: { table: { number: 50, studio_id: @studio.id } }
    assert_redirected_to tables_url
    assert_equal 2, here.people.count
  end

  test "renumbering leaves locked tables as they are" do
    table(7, row: 0, col: 0)
    locked = table(3, row: 0, col: 1, locked: true)
    table(9, row: 0, col: 2)
    table(5)
    patch renumber_tables_url
    assert_redirected_to arrange_tables_url
    assert_equal 3, locked.reload.number
    assert_equal [1, 3, 2, 4], Table.order(Arel.sql('row IS NULL, row, col')).pluck(:number)
  end

  test "resetting an option's tables leaves people at the locked ones" do
    package = Billable.create!(type: 'Guest', name: 'With Dinner', price: 1)
    PackageInclude.create!(package: package, option: @option)
    kept, gone = guests(2, package: package)
    locked = table(1, option: @option, locked: true)
    choose(kept, table: locked)
    choose(gone, table: table(2, option: @option))
    delete reset_tables_url(option_id: @option.id)
    assert_equal 'All unlocked tables have been deleted.', flash[:notice]
    assert_equal [locked], Table.where(option: @option).to_a
    assert_equal [kept], locked.person_options.map(&:person)
    assert_empty PersonOption.where(person: gone)
  end

  test "people with two of an option have one seat" do
    guest, other = guests(2)
    locked = table(1, option: @option, locked: true)
    choose(guest, table: locked)
    choose(guest)
    [assign_tables_url(option_id: @option.id), pack_tables_url(option_id: @option.id)].each do |url|
      post url
      assert_equal [guest], locked.reload.person_options.map(&:person), url
      assert_equal 1, Table.where(option: @option).count, url
    end
    assert_empty Person.with_option_unassigned(@option.id)

    choose(other)
    choose(other)
    assert_equal [other], Person.with_option_unassigned(@option.id).to_a
  end

  test "a table takes a number that only another option's tables have" do
    main = table(1)
    first, second = table(2, option: @option), table(3, option: @option)
    patch table_url(first), params: { table: { number: 1 } }
    assert_redirected_to tables_url(option_id: @option.id)
    assert_equal 'Table was successfully updated.', flash[:notice]
    assert_equal [1, 1, 3], [main, first, second].map { |t| t.reload.number }

    table(3)
    patch table_url(first), params: { table: { number: 3 } }
    assert_equal [1, 3, 1], [main, first, second].map { |t| t.reload.number }
  end

  test "groups of the same size stay in order" do
    @event.update!(table_size: 4)
    studios = ('A'..'Z').map { |letter| Studio.create!(name: "Of Three #{letter}") }
    studios.each { |studio| guests(3, studio: studio) }
    post assign_tables_url
    seated = Table.order(:row, :col).map(&:name)
    assert_equal studios.map(&:name), seated & studios.map(&:name)
  end

  test "a table without a number is refused" do
    guests(1)
    patch table_url(table(1)), params: { table: { number: '' } }
    assert_response :unprocessable_content
    assert_select '#error_explanation li', "Number can't be blank"
    post tables_url, params: { table: { number: '' } }
    assert_response :unprocessable_content
  end

  test "a refused table for an option offers the studios of those who have the option" do
    guest, = guests(1)
    table(1, option: @option)
    guests(1, studio: Studio.create!(name: 'Not Coming'))
    choose(guest)
    offered = -> { css_select('select[name="table[studio_id]"] option').map(&:text).drop(1) }
    post tables_url, params: { table: { number: 1, option_id: @option.id } }
    assert_response :unprocessable_content
    assert_equal [@studio.name], offered.call

    patch table_url(table(2, option: @option)), params: { table: { number: '' } }
    assert_response :unprocessable_content
    assert_equal [@studio.name], offered.call
  end

  test "judges and others who have an option are among those without a table" do
    staff = Studio.find_by(id: 0) || Studio.create!(id: 0, name: 'Event Staff')
    judge = Person.create!(name: 'Dines, Judge', type: 'Judge', studio: staff)
    choose(judge)
    choose(Person.find_by(id: 0) || Person.create!(id: 0, name: 'Nobody', type: 'Placeholder', studio: staff))
    assert_equal [judge], Person.with_option_unassigned(@option.id).to_a
    get tables_url(option_id: @option.id)
    assert_select 'li', 'Dines, Judge (Event Staff) - Judge'
    get new_table_url(option_id: @option.id)
    assert_select 'select[name="table[studio_id]"] option', 'Event Staff'
    [0, 1].each do |more|
      post tables_url, params: { table: { number: 1, option_id: @option.id, studio_id: 0, create_additional_tables: more } }
      assert_equal [judge], Table.find_by(option: @option).person_options.map(&:person)
      Table.destroy_all
      PersonOption.update_all(table_id: nil)
    end
  end

  test "the page to print for the tables when the event has no location" do
    [nil, ''].each do |location|
      @event.update_columns(location: location)
      Event.current = nil
      get qrcode_tables_url
      assert_response :success
    end
  end

  test "going back from a new table or from showing one is to the option's tables" do
    back = tables_path(option_id: @option.id)
    get new_table_url(option_id: @option.id)
    assert_select 'a[href=?]', back, 'Back to Tables'
    get table_url(table(1, option: @option))
    assert_select 'a[href=?]', back, 'Back to Tables'
  end

  test "tables stay where they're drawn when their arrangement is saved" do
    tables = [table(1, row: 0, col: 0), table(2, row: 1, col: 3), table(3)]
    get arrange_tables_url
    drawn = css_select('#grid > div').to_h { |div| [div['data-id'], div['style'].to_s.scan(/grid-(row|column):(\d+)/).to_h] }
    drawn[tables[2].id.to_s] = { 'row' => '2', 'column' => '1' } # as the page's script places it
    post update_positions_tables_url, params: { table: drawn.transform_values { |at| { row: at['row'], col: at['column'] } } }
    assert_response :success
    assert_equal [[0, 0], [1, 3], [1, 0]], tables.map { |t| t.reload.values_at(:row, :col) }
  end

  test "the list of tables when one that studios share has no place" do
    other = Studio.create!(name: 'At Their Table')
    mine, theirs = guests(4), guests(1, studio: other)
    Person.update_all(table_id: nil)
    [table(1, row: 0, col: 0), table(2, row: 3, col: 3), table(3)].zip(mine) { |t, person| person.update!(table: t) }
    theirs.first.update!(table: Table.find_by(number: 3))
    get list_tables_url
    assert_response :success
    assert_select 'li', /Seated Together has non-contiguous tables: 1, 2, 3/
  end

  test "the forms of a table say what they mean" do
    guests(1)
    get new_table_url
    assert_select "label[for='#{css_select('select[name="table[studio_id]"]').first['id']}']", /Fill table/
    get edit_table_url(table(1))
    assert_select '.info-box strong', 'Reset'
  end

  test "the main tables are listed when an option is called Main Event too" do
    @option.update!(name: 'Main Event')
    main, dinner = guests(2)
    Person.update_all(table_id: nil)
    main.update!(table: table(11))
    choose(dinner, table: table(22, option: @option))
    get by_studio_tables_url
    assert_equal ['Table 11', 'Table 22'], css_select('.table-banner').map { |div| div.text.strip }

    # And what's wrong with each is said apart
    pair = Studio.create!(name: 'Not Beside Them')
    StudioPair.create!(studio1: @studio, studio2: pair)
    guests(1, studio: pair, table: table(12))
    choose(guests(1, studio: Studio.create!(name: 'Unrelated')).first, table: table(23, option: @option))
    choose(Person.where(studio: pair).first, table: table(24, option: @option))
    get list_tables_url
    assert_select 'h3.text-red-700', text: 'Main Event', count: 2
  end
end
