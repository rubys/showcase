require "test_helper"

# The data that students' score sheets are printed from.
class ScoreSheetTypstTest < ActionDispatch::IntegrationTest
  setup do
    @heat = heats(:one)
    @person = @heat.entry.subject
    @judge = people(:Judy)
    @heat.scores.destroy_all
    Feedback.destroy_all # the usual skills
  end

  def sheets_for(url)
    get url
    assert_response :success
    assert_equal 'application/vnd.typst+json', response.media_type
    files = JSON.parse(response.body)
    assert_includes files.keys, 'main.typ'
    JSON.parse(Base64.strict_decode64(files['data.json']))['sheets']
  end

  def row(heat = @heat)
    sheets_for(scores_person_url(@person, format: :typst)).first['heats'].find { |row| row['number'] == heat.number.to_i.to_s }
  end

  test "students with heats have a sheet, and so do one person and a studio" do
    sheets = sheets_for scores_people_url(format: :typst)
    assert_includes sheets.map { |sheet| sheet['name'] }, @person.name
    assert_equal [@person.name], sheets_for(scores_person_url(@person, format: :typst)).map { |sheet| sheet['name'] }
    assert_includes sheets_for(scores_studio_url(@person.studio, format: :typst)).map { |sheet| sheet['name'] }, @person.name

    Score.destroy_all
    assert_empty sheets_for(scores_people_url(format: :typst))
  end

  test "feedback is spelled out, and comments are with their heat" do
    Event.current.update! open_scoring: '&', closed_scoring: '&'
    skills = Feedback.items('&').first(2)
    @heat.scores.create! judge: @judge, value: '3', good: skills.first.first, bad: skills.last.first, comments: 'Lovely arms'

    assert_equal [{ 'score' => '3', 'good' => [skills.first.last], 'bad' => [skills.last.last] }], row['lines']
    assert_equal ['Lovely arms'], row['notes']
  end

  test "a score in parts is their total, without parts that are still zero" do
    score = @heat.scores.create! judge: @judge, value: { technique: '20', execution: '21', poise: '0' }.to_json
    assert_equal '41', row['lines'].first['score']
    assert_equal ['Technique: 20, Execution: 21'], row['notes']

    score.update! value: { technique: '0' }.to_json
    assert_equal '', row['lines'].first['score']
    assert_empty row['notes']
  end

  test "Typst makes the PDF" do
    skip "Typst isn't installed" unless system('typst', '--version')

    get scores_people_url(format: :pdf, typst: true)
    assert_response :success
    assert_equal 'application/pdf', response.media_type
    assert response.body.start_with?('%PDF')
  end
end
