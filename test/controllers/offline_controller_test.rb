require "test_helper"

# The server's half of scoring without a network: the tables a judge's browser downloads, and the
# changes it sends back.
class OfflineControllerTest < ActionDispatch::IntegrationTest
  setup do
    @event = events(:one)
    Event.current = @event
    @judge = people(:Judy)
  end

  def post_changes(changes)
    post offline_changes_url(judge: @judge.id), params: changes.to_json,
      headers: { 'Content-Type' => 'application/json' }
    assert_response :success
    JSON.parse(response.body)
  end

  def score_change(score, **values)
    { 'id' => score.id, 'base_updated_at' => score.updated_at_before_type_cast,
      'heat_id' => score.heat_id, 'slot' => score.slot, 'person_id' => score.person_id,
      'value' => score.value, 'good' => score.good, 'bad' => score.bad, 'comments' => score.comments }
      .merge(values.transform_keys(&:to_s))
  end

  test "data sends the judging tables and nothing else" do
    get offline_data_url(judge: @judge.id)
    assert_response :success
    assert_equal 'no-store', response.headers['Cache-Control']
    data = JSON.parse(response.body)

    names = data['tables'].map { |t| t['name'] }
    assert_includes names, 'heats'
    assert_includes names, 'scores'
    assert_includes names, 'people'
    refute_includes names, 'payments'
    refute_includes names, 'billables'
    refute_includes names, 'answers'

    scores = data['tables'].find { |t| t['name'] == 'scores' }
    assert_match(/CREATE TABLE "scores"/, scores['schema'])
    ids = scores['rows'].map { |row| row[scores['columns'].index('id')] }
    assert_equal Score.order(:id).pluck(:id), ids

    events = data['tables'].find { |t| t['name'] == 'events' }
    studios = data['tables'].find { |t| t['name'] == 'studios' }
    people = data['tables'].find { |t| t['name'] == 'people' }
    refute_includes events['columns'], 'email'
    refute_includes events['columns'], 'heat_cost'
    refute_includes events['columns'], 'payment_due'
    refute_includes studios['columns'], 'email'
    refute_includes studios['columns'], 'student_registration_cost'
    refute_includes studios['columns'], 'default_student_package_id'
    refute_includes people['columns'], 'invoice_to_id'
    refute_includes people['columns'], 'table_id'
    refute_includes people['columns'], 'role'
    data['tables'].each do |table|
      assert_empty table['columns'] - OfflineController::COLUMNS[table['name']], table['name']
    end
    assert_includes people['columns'], 'name'
    assert_equal events['columns'].length, events['rows'].first.length

    assert data['indexes'].all? { |sql| sql.start_with?('CREATE') }
    assert data['sequence'].all? { |name, _| OfflineController::TABLES.include?(name) }
  end

  test "a changed score is set by its id" do
    score = scores(:one)
    result = post_changes('scores' => [score_change(score, value: 'S', comments: 'Lovely')])
    assert_equal({ 'changed' => 1, 'conflicts' => [] }, result)
    score.reload
    assert_equal 'S', score.value
    assert_equal 'Lovely', score.comments
  end

  test "sending the same changes twice changes nothing the second time" do
    changes = { 'scores' => [score_change(scores(:one), value: 'B')] }
    assert_equal 1, post_changes(changes)['changed']
    stamp = scores(:one).reload.updated_at
    result = post_changes(changes)
    assert_equal({ 'changed' => 0, 'conflicts' => [] }, result)
    assert_equal stamp, scores(:one).reload.updated_at
  end

  test "a score changed here meanwhile is reported and the judge's value kept" do
    score = scores(:one)
    change = score_change(score, value: 'S')
    score.update!(value: 'B', updated_at: 1.minute.from_now)
    result = post_changes('scores' => [change])
    assert_equal [{ 'id' => score.id, 'reason' => 'changed' }], result['conflicts']
    assert_equal 'S', score.reload.value
  end

  test "a new score keeps its id from the browser when no score here has had it" do
    seq = Score.connection.select_value("SELECT seq FROM sqlite_sequence WHERE name = 'scores'").to_i
    local = [seq, Score.maximum(:id)].max + 5
    change = { 'id' => nil, 'local_id' => local, 'heat_id' => heats(:three).id, 'slot' => nil,
      'person_id' => nil, 'value' => 'GH', 'good' => nil, 'bad' => nil, 'comments' => nil }
    assert_difference 'Score.count', 1 do
      post_changes('scores' => [change])
    end
    score = Score.find(local)
    assert_equal @judge.id, score.judge_id
    assert_equal 'GH', score.value
  end

  test "a new score takes a fresh id when its browser id has been used here" do
    change = { 'id' => nil, 'local_id' => scores(:one).id, 'heat_id' => heats(:three).id, 'slot' => nil,
      'person_id' => nil, 'value' => 'GH', 'good' => nil, 'bad' => nil, 'comments' => nil }
    post_changes('scores' => [change])
    score = Score.where(judge: @judge, heat: heats(:three)).sole
    refute_equal scores(:one).id, score.id
    assert_equal 'G', scores(:one).reload.value
  end

  test "a new score for a heat already scored here updates the first such score" do
    first = scores(:one)
    duplicate = Score.create!(judge: @judge, heat: first.heat, value: 'B')
    change = { 'id' => nil, 'local_id' => duplicate.id + 100, 'heat_id' => first.heat_id, 'slot' => nil,
      'person_id' => nil, 'value' => 'S', 'good' => nil, 'bad' => nil, 'comments' => nil }
    assert_no_difference 'Score.count' do
      post_changes('scores' => [change])
    end
    assert_equal 'S', first.reload.value
    assert_equal 'B', duplicate.reload.value
  end

  test "a score deleted here meanwhile is reported and made again" do
    score = scores(:one)
    change = score_change(score, value: 'S')
    score.destroy!
    result = post_changes('scores' => [change])
    assert_equal [{ 'id' => score.id, 'reason' => 'deleted' }], result['conflicts']
    assert_equal 'S', Score.where(judge: @judge, heat: score.heat_id).sole.value
  end

  test "a cleared score is deleted, and only the judge's own" do
    mine = scores(:one)
    result = post_changes('cleared' => [{ 'id' => mine.id, 'base_updated_at' => mine.updated_at_before_type_cast }])
    assert_equal({ 'changed' => 1, 'conflicts' => [] }, result)
    assert_nil Score.find_by(id: mine.id)

    other = Score.create!(judge: people(:instructor1), heat: heats(:one), value: 'G')
    post_changes('cleared' => [{ 'id' => other.id, 'base_updated_at' => other.updated_at_before_type_cast }])
    assert Score.exists?(other.id)
  end

  test "a score cleared and given again in the browser is kept" do
    cleared = scores(:one)
    seq = Score.connection.select_value("SELECT seq FROM sqlite_sequence WHERE name = 'scores'").to_i
    local = [seq, Score.maximum(:id)].max + 1
    given = { 'id' => nil, 'local_id' => local, 'heat_id' => cleared.heat_id, 'slot' => cleared.slot,
      'person_id' => cleared.person_id, 'value' => 'S', 'good' => nil, 'bad' => nil, 'comments' => nil }
    post_changes('scores' => [given],
      'cleared' => [{ 'id' => cleared.id, 'base_updated_at' => cleared.updated_at_before_type_cast }])
    assert_nil Score.find_by(id: cleared.id)
    assert_equal 'S', Score.find(local).value
  end

  test "scores not named are left alone" do
    untouched = scores(:two)
    stamp = untouched.updated_at
    post_changes('scores' => [score_change(scores(:one), value: 'S')])
    assert_equal stamp, untouched.reload.updated_at
  end

  test "the judge's settings are set" do
    post_changes('settings' => { 'sort' => 'level', 'show_assignments' => 'only' })
    judge = Judge.find_by(person: @judge)
    assert_equal 'level', judge.sort
    assert_equal 'only', judge.show_assignments
  end

  def refused(body, judge: @judge.id)
    assert_no_changes -> { [Score.order(:id).pluck(:id, :value, :updated_at), Judge.order(:id).pluck(:sort)] } do
      post offline_changes_url(judge: judge), params: body.is_a?(String) ? body : body.to_json,
        headers: { 'Content-Type' => 'application/json' }
    end
    assert_response :unprocessable_entity
    JSON.parse(response.body)['error']
  end

  def new_change(**values)
    { 'id' => nil, 'local_id' => nil, 'base_updated_at' => nil, 'heat_id' => heats(:three).id, 'slot' => nil,
      'person_id' => nil, 'value' => 'GH', 'good' => nil, 'bad' => nil, 'comments' => nil }
      .merge(values.transform_keys(&:to_s))
  end

  test "changes that aren't a JSON object are refused" do
    assert_equal "the body isn't a JSON object", refused('not json')
    assert_equal "the body isn't a JSON object", refused([])
  end

  test "changes for no judge are refused" do
    missing = Person.maximum(:id) + 1000
    assert_equal "there's no judge #{missing}", refused({ 'scores' => [new_change] }, judge: missing)
    assert_equal "there's no judge 0", refused({ 'scores' => [new_change] }, judge: 0)
  end

  test "changes are refused whole when any one is malformed" do
    good = score_change(scores(:one), value: 'S')
    assert_equal "scores[1].comments is missing", refused({ 'scores' => [good, new_change.except('comments')] })
    assert_equal "scores[0].heat_id isn't an integer or null", refused({ 'scores' => [new_change(heat_id: heats(:three).id.to_s)] })
    assert_equal "scores[0].value isn't a string or null", refused({ 'scores' => [new_change(value: 3)] })
    assert_equal "scores[0].slot isn't an integer or null", refused({ 'scores' => [new_change(slot: 1.5)] })
    assert_equal "scores[0].person_id is needed for a category score", refused({ 'scores' => [new_change(heat_id: -1)] })
    assert_equal "scores isn't a list", refused({ 'scores' => 'S' })
    assert_equal "scores[0] isn't an object", refused({ 'scores' => [1] })
    assert_equal "cleared[0].id isn't an integer", refused({ 'cleared' => [{ 'id' => scores(:one).id.to_s }] })
    assert_equal "settings isn't an object", refused({ 'settings' => 'level' })
    assert_equal "settings.show_assignments is missing", refused({ 'settings' => { 'sort' => 'level' } })
  end

  test "keys a change doesn't need are ignored" do
    result = post_changes('scores' => [score_change(scores(:one), value: 'S', note: 'extra')], 'other' => 1)
    assert_equal({ 'changed' => 1, 'conflicts' => [] }, result)
  end
end
