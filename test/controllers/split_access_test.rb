require "test_helper"

# Splitting a competition moves everyone's couples, so it takes more trust than entering people does.
# (From 75, studio owners may do what the event's staff may.)
class SplitAccessTest < ActionDispatch::IntegrationTest
  setup do
    @original_user = ENV['HTTP_X_REMOTE_USER']
    ENV['HTTP_X_REMOTE_USER'] = 'studio-owner'
    @originals = %i[trust_level authorized? owned? reload_auth].to_h { |name| [name, User.method(name)] }
    User.define_singleton_method(:trust_level) { 74 }
    User.define_singleton_method(:authorized?) { |*| false }
    User.define_singleton_method(:reload_auth) { }
    User.define_singleton_method(:owned?) { |*| true }
    reload_controller # which looks at the trust level as it loads
  end

  teardown do
    @originals.each { |name, original| User.define_singleton_method(name, original) }
    ENV['HTTP_X_REMOTE_USER'] = @original_user
    reload_controller
  end

  test "studio owners may enter people, but not split a competition" do
    get new_entry_url(primary: people(:Kathryn).id)
    assert_response :success

    dance = Dance.create!(name: 'Split Access', order: 9001, heat_length: 2)
    split = MultiLevel.create!(name: 'All of it', dance: dance, start_level: levels(:one).id, stop_level: levels(:one).id)
    post split_multi_entries_url, params: { dance: dance.id, multi_level_id: split.id, name: 'Changed' }
    assert_includes [401, 403], response.status
    assert_equal 'All of it', split.reload.name
  end

  private

  def reload_controller
    Object.send(:remove_const, :EntriesController) if Object.const_defined?(:EntriesController, false)
    load Rails.root.join('app/controllers/entries_controller.rb')
  end
end
