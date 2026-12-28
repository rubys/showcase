require "test_helper"

# The data that heat books are printed from has the heats that the pages show.
class HeatBookTypstTest < ActionDispatch::IntegrationTest
  def book(**options)
    get book_heats_url(format: :typst, **options)
    assert_response :success
    assert_equal 'application/vnd.typst+json', response.media_type
    @files = JSON.parse(response.body).transform_values { |content| Base64.strict_decode64(content) }
    JSON.parse(@files['data.json'])
  end

  def heats(data)
    data['categories'].flat_map { |category| category['heats'] }
  end

  def rows(heat)
    heat['rooms'].flat_map { |room| room['groups'].flat_map { |group| group['rows'] } }
  end

  test "the master book has the page's heats and couples" do
    data = book
    get book_heats_url

    assert_equal css_select('td.text-lg').map { |cell| cell.text[/Heat ([\d.]+)/, 1] }, heats(data).filter_map { |heat| heat['number'] if heat['title'] }
    assert_equal css_select('tr.font-base').length, heats(data).sum { |heat| rows(heat).length }
    assert_not_empty heats(data)
  end

  test "an emcee's book marks those who were in the heat before" do
    listed = heats(book(type: 'emcee')).select { |heat| heat['title'] }
    names = listed.map { |heat| rows(heat).flat_map { |row| row['one'] + row['two'] } }
    assert names.first.none? { |person| person['again'] }

    names.each_cons(2) do |before, now|
      now.each { |person| assert_equal before.any? { |other| other['name'] == person['name'] }, person['again'], person['name'] }
    end
    assert names.flatten.any? { |person| person['again'] }
  end

  test "a judge's book has a form for each solo, or none" do
    solos = Heat.where(category: 'Solo', number: 1..).distinct.count(:number)
    assert_operator solos, :>, 0

    assert_equal solos, heats(book(type: 'judge')).count { |heat| heat['solo'] }
    assert_includes @files.keys, 'arthur-murray-logo-wide.png'
    assert_equal 0, heats(book(type: 'judge', solos: 'none')).count { |heat| heat['solo'] }
  end

  test "a judge's own book has only the couples they're to score" do
    Event.current.update!(assign_judges: 1)
    judge = Person.where(type: 'Judge').first
    heat = Heat.where(category: ['Open', 'Closed'], number: 1..).first
    Score.where(heat: heat).delete_all
    Score.create!(judge: judge, heat: heat)

    assigned = Score.where(judge: judge).pluck(:heat_id)
    listed = heats(book(type: 'judge', judge: judge.id, solos: 'none')).select { |each| each['title'].to_s.match?(/\A(Open|Closed)/) }
    assert_includes listed.map { |each| each['number'] }, heat.number.to_s
    assert_equal Heat.where(id: assigned, category: ['Open', 'Closed'], number: 1..).count, listed.sum { |each| rows(each).length }
  end

  test "brings the font that the event chose for headings" do
    Event.current.update!(font_family: 'Bevan Regular')
    assert_equal 'Bevan', book['heading_font']
    assert_includes @files.keys, 'Bevan-Regular.ttf'
  end
end
