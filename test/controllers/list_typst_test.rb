require "test_helper"

# The data that the smaller lists are printed from.
class ListTypstTest < ActionDispatch::IntegrationTest
  def data_for(url)
    get url
    assert_response :success
    assert_equal 'application/vnd.typst+json', response.media_type
    files = JSON.parse(response.body)
    assert_includes files.keys, 'main.typ'
    JSON.parse(Base64.strict_decode64(files['data.json']))
  end

  def rows(number)
    data_for(djlist_heats_url(format: :typst))['sections'].flat_map { |section| section['rows'] }.select { |row| row['number'] == number.to_s }
  end

  def compete(dance, count, number: 900)
    entries = Entry.limit(count).to_a
    entries << entries.first.dup.tap(&:save!) while entries.length < count
    entries.each { |entry| Heat.create!(number: number, category: 'Multi', dance: dance, entry: entry) }
  end

  test "guests have a pass, with their package" do
    guest = Person.create!(name: 'Guest, Gail', type: 'Guest', studio: studios(:one), package: Billable.create!(type: 'Guest', name: 'Saturday', price: 10))
    people = data_for(guest_passes_people_url(format: :typst))['people']
    assert_equal Person.where(type: 'Guest').count, people.length
    assert_includes people, { 'name' => guest.display_name, 'package' => 'Saturday' }
  end

  test "professionals and the event's own staff" do
    data = data_for(staff_people_url(format: :typst))
    assert_equal Person.where(type: 'Professional').pluck(:name).sort, data['professionals'].map { |person| person['name'] }.sort
    assert_equal Studio.find(0).people.pluck(:name).sort, data['staff'].map { |person| person['name'] }.sort
  end

  test "tables with who's at them, and who isn't at any" do
    Table.destroy_all
    people(:Kathryn).update_columns(table_id: Table.create!(number: 7, row: 1, col: 2).id)

    list = data_for(list_tables_url(format: :typst))['lists'].first
    assert_equal 'Main Event', list['title']
    kathryn = { 'name' => people(:Kathryn).name, 'type' => people(:Kathryn).type }
    studio = people(:Kathryn).studio.name
    assert_equal [{ 'number' => 7, 'position' => 'Row 1, column 2', 'studios' => [{ 'name' => studio, 'people' => [kathryn] }] }], list['tables']
    waiting = list['waiting'].flat_map { |one| one['people'].map { |person| person['name'] } }
    assert_equal Person.where(type: %w[Student Professional Guest], table_id: nil).where.not(studio_id: nil).pluck(:name).sort, waiting.sort

    list = data_for(by_studio_tables_url(format: :typst))['lists'].first
    assert_equal [{ 'number' => 7, 'studios' => [studio] }], list['tables']
    assert_equal [{ 'name' => studio, 'tables' => [{ 'number' => 7, 'position' => 'Row 1, column 2', 'people' => [kathryn] }] }], list['studios']
  end

  test "answers are counted where there's a choice" do
    Question.destroy_all
    option = Billable.create!(type: 'Option', name: 'Dinner', price: 10)
    question = option.questions.create!(question_text: 'What to eat?', question_type: 'radio', choices: %w[Fish Beef], order: 1)
    question.answers.create!(person: people(:Kathryn), answer_value: 'Beef')
    question.answers.create!(person: people(:Arthur), answer_value: nil)

    shown = data_for(report_answers_url(format: :typst))['options'].first['questions'].first
    assert_equal [['Fish', 0], ['Beef', 1]], shown['counts'].map(&:values)
    assert_equal ['Beef', nil], [people(:Kathryn), people(:Arthur)].map { |person| shown['answers'].find { |answer| answer['name'] == person.name }['answer'] }
  end

  test "all dances of a heat are in the DJ's list" do
    waltz, tango = dances(:waltz), dances(:tango)
    Heat.where(number: 901).destroy_all
    [waltz, tango].each { |dance| Heat.create!(number: 901, category: 'Open', dance: dance, entry: Entry.first) }
    assert_equal ["#{waltz.name} / #{tango.name}"], rows(901).map { |row| row['play'] }
  end

  test "eight couples or fewer go straight to the final" do
    dance = Multi.first.parent
    dance.update! semi_finals: true, heat_length: 2
    compete dance, 8
    assert_equal ['Dance 1', 'Dance 2'], rows(900).map { |row| row['part'] }

    Heat.where(number: 900).destroy_all
    compete dance, 9
    assert_equal ['Semi-final 1', 'Semi-final 2', 'Final 1', 'Final 2'], rows(900).map { |row| row['part'] }
  end

  test "a dance with several parts can be danced beside one without" do
    Heat.where(number: 902).destroy_all
    dance = Multi.first.parent
    dance.update! heat_length: 1
    [dance, dances(:waltz)].each { |one| Heat.create!(number: 902, category: 'Multi', dance: one, entry: Entry.first) }
    assert_equal 1, rows(902).length
    assert_includes rows(902).first['play'], dances(:waltz).name
  end

  test "Typst makes the PDFs" do
    skip "Typst isn't installed" unless system('typst', '--version')

    [guest_passes_people_url(format: :pdf, typst: true), staff_people_url(format: :pdf, typst: true), list_tables_url(format: :pdf, typst: true),
     by_studio_tables_url(format: :pdf, typst: true), report_answers_url(format: :pdf, typst: true), djlist_heats_url(format: :pdf, typst: true)].each do |url|
      get url
      assert_response :success
      assert_equal 'application/pdf', response.media_type
      assert response.body.start_with?('%PDF')
    end
  end
end
