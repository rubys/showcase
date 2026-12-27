require 'test_helper'

# The settings on the agenda page, and what a locked agenda allows.
class AgendaSettingsTest < ActionDispatch::IntegrationTest
  setup do
    @event = events(:one)
    @event.update!(max_heat_size: 9)
    Event.current = @event
  end

  def numbers = Heat.order(:id).pluck(:number)

  def save_settings(**settings)
    patch event_url(@event), params: { event: settings, tab: 'Categories' }
  end

  test "heats are made again when a setting that they go by changes" do
    save_settings heat_length: 75, max_heat_size: 9
    assert_equal 'Event was successfully updated.', flash[:notice]
    save_settings heat_length: 75, max_heat_size: 2
    assert_redirected_to categories_url(settings: 'on')
    assert_match(/heats generated/, flash[:notice])
  end

  test "a page from before the agenda was locked doesn't make the heats again" do
    post redo_heats_url
    Heat.where('number > 0').first.update_columns(number: 77.5)
    Heat.where('number > 0').last.update_columns(number: -3)
    Heat.update_all(prev_number: 1)
    @event.update!(locked: true)

    [redo_heats_url, redo_categories_url, renumber_heats_url, undo_heats_url, clean_heats_url].each do |url|
      assert_no_changes('numbers', url) { post url }
      assert_equal 'The agenda is locked; unlock it to do that.', flash[:notice], url
    end

    assert_no_changes('numbers') { save_settings max_heat_size: 2 }
    assert_equal 'Event was successfully updated. The agenda is locked, so its heats are as they were.', flash[:notice]
  end

  test "heats of a locked agenda can still be given a number" do
    post redo_heats_url
    @event.update!(locked: true)
    post renumber_heats_url, as: :turbo_stream, params: { before: 1, after: 2 }
    assert_response :success
  end

  test "says why settings can't be saved" do
    @event.update_columns(date: 'whenever')
    save_settings heat_length: 75
    assert_redirected_to categories_url(settings: 'on')
    assert_equal 'Date is missing or invalid', flash[:alert]
  end
end
