require "test_helper"

# The data that heat sheets are printed from has the heats that the pages show.
class HeatSheetTypstTest < ActionDispatch::IntegrationTest
  def sheets_for(url)
    get url
    assert_response :success
    assert_equal 'application/vnd.typst+json', response.media_type
    files = JSON.parse(response.body)
    assert_includes files.keys, 'main.typ'
    JSON.parse(Base64.strict_decode64(files['data.json']))['sheets']
  end

  def rows(section)
    section['days'].flat_map { |day| day['rows'] }
  end

  test "everybody with heats has a sheet, with all of them" do
    sheets = sheets_for heats_people_url(format: :typst)
    listed = sheets.select { |sheet| sheet['kind'] == 'person' }.flat_map { |sheet| sheet['sections'] }

    get heats_people_url
    tables = css_select('table').reject { |table| table.at_css('thead td').text.strip.empty? }
    assert_not_empty listed
    assert_equal tables.map { |table| table.css('tbody tr.text-sm').length }.first(listed.length), listed.map { |section| rows(section).length }
  end

  test "one person's sheet, and a studio's" do
    sheets = sheets_for heats_person_url(people(:Kathryn), format: :typst)
    assert_equal [people(:Kathryn).name], sheets.map { |sheet| sheet['name'] }

    Event.current.update! print_studio_heats: true
    sheets = sheets_for heats_studio_url(studios(:one), format: :typst)
    assert_equal studios(:one).name, sheets.last['name']
    assert_equal 'studio', sheets.last['kind']
    assert rows(sheets.last['sections'].first).all? { |row| row['who'].length == 2 }
  end

  test "many sheets are made in parts, which have each of them once" do
    get heats_people_url(format: :typst)
    files = JSON.parse(response.body)
    data = JSON.parse(Base64.strict_decode64(files['data.json']))
    assert_equal 1, data['parts']

    total = data['sheets'].sum { |sheet| sheet['sections'].sum { |section| rows(section).length } }
    stub_const(HeatSheetHelper, :HEATS_IN_PART, total.fdiv(3).ceil) do
      get heats_people_url(format: :typst)
      files = JSON.parse(response.body)
      assert_equal 3, JSON.parse(Base64.strict_decode64(files['data.json']))['parts']
    end

    skip "Typst isn't installed" unless system('typst', '--version')
    Dir.mktmpdir do |dir|
      files.each { |name, content| File.binwrite File.join(dir, name), Base64.strict_decode64(content) }
      headings = (1..3).map do |part|
        found, status = Open3.capture2 'typst', 'query', '--root', dir, '--font-path', dir, '--input', "part=#{part}",
          File.join(dir, 'main.typ'), 'heading.where(level: 1)', '--field', 'body', err: File::NULL
        assert status.success?
        JSON.parse(found).map { |heading| heading['text'] }
      end
      assert headings.count(&:any?) > 1
      assert_equal data['sheets'].map { |sheet| sheet['name'] }, headings.flatten
    end
  end

  test "scratched heats are marked, and not counted" do
    before = sheets_for(heats_person_url(people(:Kathryn), format: :typst)).first['sections'].first
    assert rows(before).none? { |row| row['scratched'] }

    entries = Entry.where(lead: people(:Kathryn)).or(Entry.where(follow: people(:Kathryn)))
    heat = Heat.where(entry: entries, number: 1.., category: ['Open', 'Closed']).first
    heat.update_columns(number: -heat.number)

    after = sheets_for(heats_person_url(people(:Kathryn), format: :typst)).first['sections'].first
    assert_equal 1, rows(after).count { |row| row['scratched'] }
    assert_equal rows(before).length, rows(after).length
    assert_not_equal before['totals'], after['totals']
  end

  test "a competition of several dances is in the ballroom that the heat book says" do
    dance = Multi.first.parent
    entries = Entry.joins(:lead, :follow).where(people: { type: %w[Student Professional] }).first(4)
    Heat.where(category: 'Multi').destroy_all
    entries.each { |entry| Heat.create!(number: 900, category: 'Multi', dance: dance, entry: entry) }
    Event.current.update! ballrooms: 4
    Studio.update_all ballroom: nil
    Category.update_all ballrooms: nil

    get book_heats_url(format: :typst)
    data = JSON.parse(Base64.strict_decode64(JSON.parse(response.body)['data.json']))
    heat = data['categories'].flat_map { |category| category['heats'] }.find { |heat| heat['number'] == '900' }
    rooms = heat['rooms'].flat_map do |room|
      room['groups'].flat_map { |group| group['rows'].flat_map { |row| (row['one'] + row['two']).map { |person| [person['name'], room['room']] } } }
    end

    sheets = sheets_for(heats_people_url(format: :typst)).select { |sheet| sheet['kind'] == 'person' }
    said = sheets.flat_map do |sheet|
      rows(sheet['sections'].first).select { |row| row['number'] == '900' }.map { |row| [sheet['name'].split(/,\s*/).rotate.join(' '), row['room']] }
    end
    assert_equal %w[A B], rooms.map(&:last).uniq.sort
    assert_equal rooms.sort.uniq, said.sort.uniq
  end

  test "the total for a professional's couples doesn't include their own heats" do
    entry = Entry.joins(:heats).where.not(lead: people(:Arthur)).where.not(follow: people(:Arthur)).where(heats: { number: 1.. }).first
    entry.update_columns(instructor_id: people(:Arthur).id)

    sheets = sheets_for heats_people_url(format: :typst)
    couples = sheets.flat_map { |sheet| sheet['sections'] }.select { |section| section['title'] == 'Couples' }
    assert_not_empty couples
    couples.each do |section|
      scheduled = rows(section).count { |row| !row['scratched'] && row['number'] != '–' }
      assert_equal scheduled, section['totals'].scan(/\d+/).sum(&:to_i)
    end
  end
end
