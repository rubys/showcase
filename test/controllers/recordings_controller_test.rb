require "test_helper"

class RecordingsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @recording = recordings(:one)
  end

  test "should get index" do
    get recordings_url
    assert_response :success
  end

  test "should get new" do
    get new_recording_url
    assert_response :success
  end

  test "should create recording" do
    assert_difference("Recording.count") do
      post recordings_url, params: { recording: { heat_id: @recording.heat_id, judge_id: @recording.judge_id } }
    end

    assert_redirected_to recording_url(Recording.last)
  end

  test "should show recording" do
    get recording_url(@recording)
    assert_response :success
  end

  test "should get edit" do
    get edit_recording_url(@recording)
    assert_response :success
  end

  test "should update recording" do
    patch recording_url(@recording), params: { recording: { heat_id: @recording.heat_id, judge_id: @recording.judge_id } }
    assert_redirected_to recording_url(@recording)
  end

  test "should destroy recording" do
    assert_difference("Recording.count", -1) do
      delete recording_url(@recording)
    end

    assert_redirected_to recordings_url
  end

  test "a student hears what was recorded for them, with the link from their page" do
    student = @recording.heat.entry.follow
    Event.current.update!(judge_recordings: true)
    upload

    get person_url(student)
    link = css_select('a').find { |a| a.text == 'Recordings' }['href']
    get link

    assert_response :success
    assert_select 'h1', "Recordings for #{student.display_name}"
    assert_select 'audio source[type="audio/mp4"]', count: 1
    # The code on the page is for the student's own device
    assert_equal student.id, RecordingsController.new.send(:decode_student_token, css_select('[title]').last['title'].split('/').last)
  end

  test "a student's link stops working after a month, and a made-up one never does" do
    link = student_recordings_path(RecordingsController.encode_student_token(people(:student_one).id))
    travel 29.days
    get link
    assert_response :success
    travel 2.days
    get link
    assert_redirected_to root_path

    get student_recordings_path('made-up')
    assert_redirected_to root_path
  end

  test "the couples to choose from are those of the heat, also when stepping from heat to heat" do
    get recording_heat_url(judge: people(:Judy).id, heat: heats(:one).number)
    assert_response :success
    assert_select '#subject-select option', Heat.where(number: heats(:one).number).count
    # Turbo would keep these from the heat before
    assert_select '[data-turbo-permanent]', false
  end

  test "a recording is kept as sound, and its place is given for deleting it" do
    upload
    assert_response :success
    assert_equal recording_path(@recording), response.parsed_body['path']
    assert_equal 'audio/mp4', @recording.reload.audio.content_type
    assert_match(/\Arecording-\d+-\d+-\d+\.mp4\z/, @recording.audio.filename.to_s)

    delete recording_path(@recording), as: :json
    assert_response :no_content
  end

  test "finals have a page to record on" do
    dance = dances(:aa_smooth)
    dance.update!(heat_length: 2, semi_finals: true)
    dance.multi_children.destroy_all
    [[1, dances(:waltz)], [2, dances(:tango)]].each { |slot, each| Multi.create!(parent: dance, dance: each, slot: slot) }

    others = Array.new(8) { Heat.create!(number: heats(:five).number, entry: entries(:one), dance: dance, category: 'Multi') }
    show = ->(slot) { get recording_heat_slot_url(judge: people(:Judy).id, heat: heats(:five).number, slot: slot) }
    path = ->(slot) { recording_heat_slot_path(judge: people(:Judy).id, heat: heats(:five).number, slot: slot) }

    show.(2)
    assert_select 'h1', /Semi-final\s+2 of 2:\s+Tango/
    assert_equal path.(3), css_select('a[rel=next]').first['href']
    show.(3)
    assert_select 'h1', /Final\s+1 of 2:\s+Waltz/

    # The heat after this starts from its last dance
    after = Heat.create!(number: heats(:five).number + 0.5, entry: entries(:one), dance: dances(:waltz), category: 'Closed')
    get recording_heat_url(judge: people(:Judy).id, heat: after.number)
    assert_equal path.(4), css_select('a[rel=prev]').first['href']

    # With eight couples, that's all there is
    others.last.destroy!
    show.(2)
    assert_select 'h1', /Final\s+2 of 2:\s+Tango/
    assert_equal recording_heat_path(judge: people(:Judy).id, heat: after.number), css_select('a[rel=next]').first['href']
  end

  test "heats follow each other by number, whatever the order of their categories" do
    Heat.update_all('number = -number')
    Category.where(id: [categories(:one).id, categories(:two).id]).each_with_index { |category, i| category.update!(order: 100 - i) }
    first, second, third = [categories(:one), categories(:two), categories(:one)].each_with_index.map do |category, i|
      dance = Dance.create!(name: "Step #{i}", order: 9000 + i, open_category: category, closed_category: category)
      Heat.create!(number: i + 1, entry: entries(:one), dance: dance, category: 'Closed')
    end

    get recording_heat_url(judge: people(:Judy).id, heat: second.number)

    assert_equal recording_heat_path(judge: people(:Judy).id, heat: first.number), css_select('a[rel=prev]').first['href']
    assert_equal recording_heat_path(judge: people(:Judy).id, heat: third.number), css_select('a[rel=next]').first['href']
    # And back to the list they were chosen from
    assert_equal judge_heatlist_path(judge: people(:Judy).id, style: 'recordings', anchor: "heat_#{second.id}"), css_select('a[rel=up]').first['href']
  end

  test "a heat of several dances isn't named after one of them" do
    waltz, tango = %w[Aa Bb].map.with_index { |name, i| Dance.create!(name: "#{name} Shared", order: 9000 + i, open_category: categories(:one)) }
    [waltz, tango, waltz].each { |dance| Heat.create!(number: 77, entry: entries(:one), dance: dance, category: 'Open') }

    get recording_heat_url(judge: people(:Judy).id, heat: 77)

    assert_select 'h1', /Heat 77:\s+Open #{categories(:one).name}/
  end

  private

  def upload
    post upload_recording_url(judge_id: people(:Judy).id, heat_id: @recording.heat_id), params: "\x00\x00\x00\x18ftypmp42sound".b,
      headers: { 'CONTENT_TYPE' => 'audio/mp4;codecs=opus' }
  end
end
