require "test_helper"

# What's exported from the Publish page.
class ExportsTest < ActionDispatch::IntegrationTest
  setup do
    Score.destroy_all
    @judge = people(:Kathryn).dup.tap { |judge| judge.update!(name: 'Marks, Jo', type: 'Judge', level: nil, age: nil, back: nil, role: nil, studio: studios(:zero)) }
    @heat = Heat.where(number: 1..).order(:id).first
  end

  def comments
    get comments_scores_url(format: :csv)
    assert_response :success
    CSV.parse(response.body, headers: true).map(&:to_h)
  end

  def sheets(url)
    get url
    assert_response :success
    JSON.parse(response.body)
  end

  test "comments have the student's own studio" do
    lead, follow = people(:Arthur).dup, people(:Kathryn).dup
    lead.update! name: 'Lead, Lee', type: 'Professional', studio: studios(:one), back: nil
    follow.update! name: 'Follow, Fay', type: 'Student', studio: studios(:two)
    @heat.entry.update_columns lead_id: lead.id, follow_id: follow.id
    Score.create! judge: @judge, heat: @heat, comments: 'Nice'
    assert_equal [['Follow, Fay', studios(:two).name]], comments.map { |row| row.values_at('Student', 'Studio') }
  end

  test "comments on all that a student danced in a category" do
    category = Category.first
    Score.create! judge: @judge, heat_id: -category.id, person: people(:Kathryn), comments: 'All good'
    Score.create! judge: @judge, heat: @heat, comments: 'Nice'
    row = comments.first
    assert_equal [nil, category.name, people(:Kathryn).name, nil, people(:Kathryn).studio.name, 'Marks, Jo', 'All good'], row.values
    assert_operator comments.length, :>, 1
  end

  test "scores for each dance of a heat" do
    dances = Multi.first.parent
    dances.update! heat_length: 3
    heat = Heat.create! number: 800, category: 'Multi', dance: dances, entry: @heat.entry
    { 3 => '2', 1 => '1' }.each { |slot, value| Score.create! judge: @judge, heat: heat, slot: slot, value: value }
    Score.create! judge: @judge, heat: @heat, value: '{"Technique":4,"Timing":5}'

    heats = sheets(event_json_url)['Heats']
    assert_equal '1 / - / 2', heats.find { |row| row['Number'] == 800 }['Jo']
    assert_includes heats.map { |row| row['Jo'] }, 'Technique: 4, Timing: 5'

    mine = sheets(judge_json_url)['Jo Marks']
    assert_equal ['1 / - / 2'], mine.select { |row| row['Heat'] == 800 }.map { |row| row['Score'] }
    assert_equal 2, mine.length
  end

  test "scores for all that a student danced in a category" do
    category = Category.first
    Score.create! judge: @judge, heat_id: -category.id, person: people(:Kathryn), value: 'B'
    row = sheets(judge_json_url)['Jo Marks'].sole
    assert_equal [nil, people(:Kathryn).name, category.name, 'B'], row.values_at('Heat', 'Student', 'Dance', 'Score')
    assert_equal 'Score', row.keys.last
  end

  test "judges with the same first name" do
    other = @judge.dup.tap { |judge| judge.update! name: 'Quill, Jo' }
    { @judge => 'G', other => 'S' }.each { |judge, value| Score.create! judge: judge, heat: @heat, value: value }
    row = sheets(event_json_url)['Heats'].find { |heat| heat['Jo Marks'] }
    assert_equal %w[G S], row.values_at('Jo Marks', 'Jo Quill')
  end

  test "no ages where they aren't tracked" do
    Score.create! judge: @judge, heat: @heat, value: 'G'
    Event.current.update! track_ages: true
    assert_match(/\A\w+ - \w+\z/, sheets(judge_json_url)['Jo Marks'].sole['Category'])

    Event.current.update! track_ages: false
    assert_match(/\A\w+\z/, sheets(judge_json_url)['Jo Marks'].sole['Category'])
    assert sheets(event_json_url)['Heats'].none? { |row| row['Category'].include?(' - ') }
  end
end
