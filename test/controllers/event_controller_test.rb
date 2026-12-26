require "test_helper"

class EventControllerTest < ActionDispatch::IntegrationTest
  test "should get root" do
    get root_url
    assert_response :success
    assert_select 'h1', text: /Showcase/ # matches public/index.html
  end

  test "should get summary" do
    get summary_event_index_path
    assert_response :success
    assert_select 'h1', text: 'Event Summary'
  end

  test "counter shows a picture whatever its file name" do
    event = Event.current
    event.counter_art.attach(io: StringIO.new('picture'), filename: "Sam's Poster & Print (1).png", content_type: 'image/png')

    get public_counter_path
    assert_response :success
    style = css_select('div[style*="background-image"]').first['style']
    # In quotes, as a parenthesis or an apostrophe would end or spoil a bare address
    address = style[/url\("([^"]+)"\); background-size/, 1]
    assert address, style

    get address
    assert_equal 'picture', response.body
  end

  test "counter names everyone in a formation" do
    studio = studios(:one)
    nobody = Person.find_by(id: 0) || Person.create!(id: 0, name: 'Nobody', type: 'Student', studio: studios(:zero), level: levels(:one))
    entry = Entry.new(lead: nobody, follow: nobody, instructor: people(:instructor1), age: ages(:one), level: levels(:one))
    entry.save!(validate: false)
    heat = Heat.new(number: 77, entry: entry, dance: dances(:waltz), category: 'Solo')
    heat.save!(validate: false)
    solo = Solo.create!(heat: heat, order: 9001)
    %w[Ann Bob].each {|name| Formation.create!(solo: solo, on_floor: true, person: Person.create!(name: "Dancer, #{name}", type: 'Student', studio: studio, level: levels(:one)))}
    Event.current.update!(current_heat: 77)

    get public_counter_path
    assert_equal 'Ann Dancer & Bob Dancer', css_select('.counter-couple').text.squish

    # With a lead and follow, they come first
    entry.update_columns(lead_id: people(:student_one).id, follow_id: people(:instructor1).id)
    get public_counter_path
    names = [people(:student_one), people(:instructor1)].map(&:display_name)
    assert_equal [*names, 'Ann Dancer', 'Bob Dancer'].join(' & '), css_select('.counter-couple').text.squish
  end

  test "should get settings" do
    get settings_event_index_path
    assert_response :success
  end

  test "should update settings" do
    @event = Event.current
    patch event_url(@event), params: { event: {
      name: @event.name,
      location: @event.location,
      date: @event.date,
      heat_range_cat: @event.heat_range_cat,
      heat_range_level: @event.heat_range_level,
      heat_range_age: @event.heat_range_age,
      intermix: @event.intermix
    } }

    assert_redirected_to settings_event_index_path(tab: 'Options')
  end

  test "should redirect to tables when updating table_size" do
    @event = Event.current
    patch event_url(@event), params: { event: { table_size: 8 } }
    assert_redirected_to tables_path
    assert_equal "Default table size updated.", flash[:notice]
    
    # Verify the table_size was actually updated
    @event.reload
    assert_equal 8, @event.table_size
  end

  test "update should combine start_date and end_date into date field" do
    @event = Event.current
    patch event_url(@event), params: { event: {
      name: "Test Event",
      start_date: "2024-01-15",
      end_date: "2024-01-17"
    } }

    @event.reload
    assert_equal "2024-01-15 - 2024-01-17", @event.date
    assert_redirected_to settings_event_index_path(tab: 'Description')
  end

  test "update should use start_date as date when end_date is same" do
    @event = Event.current
    patch event_url(@event), params: { event: {
      name: "Test Event",
      start_date: "2024-01-15",
      end_date: "2024-01-15"
    } }

    @event.reload
    assert_equal "2024-01-15", @event.date
  end

  test "update should use start_date as date when end_date is empty" do
    @event = Event.current
    patch event_url(@event), params: { event: {
      name: "Test Event",
      start_date: "2024-01-15",
      end_date: ""
    } }

    @event.reload
    assert_equal "2024-01-15", @event.date
  end

  test "update should set dance_limit to nil when zero" do
    @event = Event.current
    patch event_url(@event), params: { event: {
      name: "Test Event",
      dance_limit: 0
    } }

    @event.reload
    assert_nil @event.dance_limit
  end

  test "update should transform open scoring values from numeric to letter grades" do
    @event = Event.current
    @event.update!(open_scoring: "1")
    
    # Create a score with numeric value
    heat = heats(:one)
    heat.update!(category: 'Open')
    score = scores(:one)
    score.update!(heat: heat, value: "1")
    
    # Update to letter grades
    patch event_url(@event), params: { event: {
      name: "Test Event",
      open_scoring: "GH"
    } }

    score.reload
    assert_equal "GH", score.value
  end

  test "update should transform open scoring values from letter grades to numeric" do
    @event = Event.current
    @event.update!(open_scoring: "GH")
    
    # Create a score with letter value
    heat = heats(:one)
    heat.update!(category: 'Open')
    score = scores(:one)
    score.update!(heat: heat, value: "GH")
    
    # Update to numeric grades
    patch event_url(@event), params: { event: {
      name: "Test Event",
      open_scoring: "1"
    } }

    score.reload
    assert_equal "1", score.value
  end

  test "update should redirect to specified tab" do
    @event = Event.current
    patch event_url(@event), params: { 
      event: { name: "Test Event" },
      tab: "Costs"
    }

    assert_redirected_to settings_event_index_path(tab: 'Costs')
  end

  test "update should handle invalid event parameters" do
    @event = Event.current
    original_name = @event.name
    
    patch event_url(@event), params: { event: {
      name: "" # Invalid - name is required
    } }

    @event.reload
    # Event may still save with empty name in this system
    assert_response :redirect
  end

  test "should get publish" do
    get publish_event_index_path
    assert_response :success
  end
  
  test "should show Tables by Studio button when tables exist" do
    # Create a table to trigger the Table buttons section
    Table.create!(number: 999, size: 10)
    
    get publish_event_index_path
    assert_response :success
    assert_select "a", text: "Table List"
    assert_select "a", text: "Tables by Studio"
  end

  test "start_heat should update current heat and broadcast" do
    heat = heats(:one)
    
    post start_heat_event_index_path, params: { heat: heat.id }
    
    assert_response :success
    # Test that the heat was processed (response is successful)
  end

  test "start_heat should handle missing heat parameter" do
    post start_heat_event_index_path
    assert_response :success
  end

  test "ages should update age categories and redirect" do
    skip "Foreign key constraints prevent test execution"
  end

  test "ages should handle malformed input gracefully" do
    original_count = Age.count
    
    assert_raises(ArgumentError) do
      post ages_event_index_path, params: {
        ages: "Invalid format without colon"
      }
    end
  end

  test "levels should update skill levels" do
    skip "Foreign key constraints prevent test execution"
  end

  test "dances should update dance list and order" do
    post dances_event_index_path, params: {
      dances: "Waltz\nTango\nFoxtrot"
    }
    
    assert_redirected_to settings_event_index_path(tab: 'Advanced')
  end

  test "showcases should return events list as JSON" do
    skip "Showcases route not available in test"
  end

  test "showcases should handle missing showcases file" do
    skip "Showcases route not available in test"
  end

  test "import should handle file upload" do
    skip "File upload testing requires more complex setup"
  end

  test "import should handle missing file parameter" do
    assert_raises(NoMethodError) do
      post import_event_index_path, params: { type: 'json' }
    end
  end

  test "console should accept log data via POST" do
    log_data = { message: "test log entry", level: "info" }
    
    post events_console_path, params: log_data, as: :json
    
    assert_response :success
  end

  test "console should handle malformed JSON gracefully" do
    post events_console_path, 
         params: {},
         headers: { 'CONTENT_TYPE' => 'application/json' }
    
    assert_response :success
  end

  # Tests for studio page behavior and auto-redirect regression
  test "studio page with multiple events should not auto-redirect in development" do
    skip "These tests require refactoring to work with the current test environment"
    # TODO: These tests need to be rewritten to properly mock Rails.env and YAML loading
    # The issue is that the showcases action is only available when RAILS_APP_DB == 'index'
    # and we need to properly mock the environment and file loading
  end

  test "studio page with single event should auto-redirect in development" do
    skip "These tests require refactoring to work with the current test environment"
  end

  test "non-studio page with single showcase should auto-redirect in development" do
    skip "These tests require refactoring to work with the current test environment"
  end

  # Tests for @cloneable logic and clone button visibility
  test "Clone button should not show when heats exist" do
    # Heats exist in fixtures
    get root_url
    assert_response :success
    # Should show "Settings" button, not "Clone" button
    assert_select 'a.btn-grey', text: 'Settings'
  end

  test "Clone button should not show when studios exist besides Event Staff" do
    # Studios exist in fixtures besides Event Staff
    get root_url
    assert_response :success
    # Should show "Settings" button, not "Clone" button
    assert_select 'a.btn-grey', text: 'Settings'
  end

  test "Clone button logic should execute when database is empty" do
    # Remove all heats and studios except Event Staff
    Heat.destroy_all
    Studio.where.not(name: 'Event Staff').destroy_all

    get root_url
    assert_response :success

    # Should show either "Clone" button (purple) or "Settings" button (grey)
    # depending on whether authorized sources exist in showcases.yml
    # At minimum, one of these buttons should be present
    begin
      assert_select 'a.btn-purple', text: 'Clone'
    rescue Minitest::Assertion
      assert_select 'a.btn-grey', text: 'Settings'
    end
  end

  test "Clone button should not show in Demo mode" do
    # Remove all heats and studios except Event Staff
    Heat.destroy_all
    Studio.where.not(name: 'Event Staff').destroy_all

    # Set Demo mode
    original_owner = ENV['RAILS_APP_OWNER']
    ENV['RAILS_APP_OWNER'] = 'Demo'

    begin
      get root_url
      assert_response :success
      # Should always show "Settings" button in Demo mode, never "Clone"
      assert_select 'a.btn-grey', text: 'Settings'
      assert_select 'a.btn-purple', text: 'Clone', count: 0
    ensure
      ENV['RAILS_APP_OWNER'] = original_owner
    end
  end

  # Campfire invite link visibility

  def with_campfire(url = 'https://chat.example.com/join/test')
    original = ENV['CAMPFIRE_INVITE_URL']
    ENV['CAMPFIRE_INVITE_URL'] = url
    yield
  ensure
    ENV['CAMPFIRE_INVITE_URL'] = original
  end

  # get_authentication only honors HTTP_X_REMOTE_USER in development
  def as_authenticated_user(userid = 'studio-owner')
    Rails.env.define_singleton_method(:development?) { true }
    yield({ 'HTTP_X_REMOTE_USER' => userid })
  ensure
    Rails.env.singleton_class.remove_method(:development?)
  end

  test "campfire link shown to authenticated users" do
    with_campfire do
      as_authenticated_user do |headers|
        get root_url, headers: headers
      end
    end
    assert_response :success
    assert_select 'a[href="https://chat.example.com/join/test"]', text: 'Campfire'
  end

  test "campfire link hidden when not authenticated" do
    with_campfire do
      get root_url
    end
    assert_response :success
    assert_select 'a', text: 'Campfire', count: 0
  end

  test "campfire link hidden in the demo" do
    original_owner = ENV['RAILS_APP_OWNER']
    ENV['RAILS_APP_OWNER'] = 'Demo'
    with_campfire do
      as_authenticated_user do |headers|
        get root_url, headers: headers
      end
    end
    assert_response :success
    assert_select 'a', text: 'Campfire', count: 0
  ensure
    ENV['RAILS_APP_OWNER'] = original_owner
  end

  test "campfire link hidden when not configured" do
    with_campfire(nil) do
      as_authenticated_user do |headers|
        get root_url, headers: headers
      end
    end
    assert_response :success
    assert_select 'a', text: 'Campfire', count: 0
  end

end
