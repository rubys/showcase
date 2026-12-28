require "test_helper"

class SongsControllerTest < ActionDispatch::IntegrationTest
  include ActionView::RecordIdentifier

  setup do
    @song = songs(:one)
  end

  test "should get index" do
    get songs_url
    assert_response :success
  end

  test "should get new" do
    get new_song_url
    assert_response :success
  end

  test "should create song" do
    assert_difference("Song.count") do
      post songs_url, params: { song: { artist: @song.artist, dance_id: @song.dance_id, order: @song.order+9, title: @song.title+'x' } }
    end

    assert_redirected_to song_url(Song.last)
  end

  test "should show song" do
    get song_url(@song)
    assert_response :success
  end

  test "should get edit" do
    get edit_song_url(@song)
    assert_response :success
  end

  test "should update song" do
    patch song_url(@song), params: { song: { artist: @song.artist, dance_id: @song.dance_id, order: @song.order, title: @song.title } }
    assert_redirected_to song_url(@song)
  end

  test "a title that can't be used is said to be so" do
    other = Song.create!(dance: @song.dance, title: "Another", order: 9)

    ["", other.title].each do |title|
      patch song_url(@song), params: { song: { title: title } }
      assert_response :unprocessable_content
      assert_select "#error_explanation li"
      assert_select "select#song_dance_id option[selected]", text: @song.dance.name

      post songs_url, params: { song: { title: title, dance_id: @song.dance_id } }
      assert_response :unprocessable_content
      assert_select "#error_explanation li"
    end
  end

  test "should destroy song" do
    dance = @song.dance

    assert_difference("Song.count", -1) do
      delete song_url(@song)
    end

    assert_redirected_to dance_songlist_url(dance)
  end

  test "says how many songs were uploaded" do
    upload "First.mp3", "Second.mp3"

    assert_redirected_to dance_songlist_url(@song.dance)
    assert_equal "2 songs successfully uploaded.", flash[:notice]
  end

  test "a song that is already there is left alone, and the rest are uploaded" do
    upload "First.mp3"

    assert_difference("Song.count", 1) do
      upload "First.mp3", "Second.mp3"
    end

    assert_redirected_to dance_songlist_url(@song.dance)
    assert_equal "1 song successfully uploaded. Already there: First.", flash[:notice]
  end

  test "artists are still shown once a song is moved" do
    @song.update!(artist: "The Band")
    other = Song.create!(dance: @song.dance, title: "Another", order: 9)

    post drop_songs_url, params: { source: other.id, target: @song.id }, as: :turbo_stream

    assert_response :success
    assert_equal [other.id, @song.id], @song.dance.songs.ordered.pluck(:id)
    assert_select "tr##{dom_id @song} td", text: "The Band"
  end

  private

  def upload(*names)
    files = names.map do |name|
      Rack::Test::UploadedFile.new(StringIO.new("not really music"), "audio/mpeg", original_filename: name)
    end

    post dance_song_upload_url(@song.dance), params: { song: { files: files } }
  end
end
