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
end
