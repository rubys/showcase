require "test_helper"

# At trust level 25, studio owners may edit solos, but only those danced by
# people from a studio they own.
class SoloOwnershipTest < ActionDispatch::IntegrationTest
  setup do
    @solo = solos(:one)
    entry = @solo.heat.entry
    @lead_studio = Studio.create!(name: 'Lead Studio', tables: 0)
    @follow_studio = Studio.create!(name: 'Follow Studio', tables: 0)
    @other_studio = Studio.create!(name: 'Other Studio', tables: 0)
    entry.lead.update_columns(studio_id: @lead_studio.id)
    entry.follow.update_columns(studio_id: @follow_studio.id)

    @original_user = ENV['HTTP_X_REMOTE_USER']
    ENV['HTTP_X_REMOTE_USER'] = 'studio-owner'
    @originals = %i[trust_level authorized? owned? reload_auth].to_h { |name| [name, User.method(name)] }
    owns = -> { @owns }
    User.define_singleton_method(:trust_level) { 50 }
    User.define_singleton_method(:authorized?) { |*| false }
    User.define_singleton_method(:reload_auth) { }
    # As User.owned? does: without a studio, owning any will do.
    User.define_singleton_method(:owned?) { |_userid, studio = nil| studio.nil? || studio.name == owns.call.name }
    reload_controller # which looks at the trust level as it loads
  end

  teardown do
    @originals.each { |name, original| User.define_singleton_method(name, original) }
    ENV['HTTP_X_REMOTE_USER'] = @original_user
    reload_controller
  end

  test "owners of either partner's studio may edit a solo" do
    [@lead_studio, @follow_studio].each do |studio|
      @owns = studio
      get edit_solo_url(@solo)
      assert_response :success, studio.name
    end
  end

  test "owners of the studio of someone in a formation may edit it" do
    @owns = @other_studio
    dancer = Person.create!(name: 'Dancer, Another', type: 'Professional', studio: @other_studio)
    Formation.create!(solo: @solo, person: dancer, on_floor: true)
    get edit_solo_url(@solo)
    assert_response :success
  end

  test "owners of another studio may not edit, change or remove a solo" do
    @owns = @other_studio
    get edit_solo_url(@solo)
    assert_refused

    patch solo_url(@solo), params: { solo: { dance_id: @solo.heat.dance_id } }
    assert_refused

    assert_no_difference(['Solo.count', 'Heat.count']) do
      delete solo_url(@solo), params: { primary: @solo.heat.entry.lead_id }
    end
    assert_refused
  end

  private

  # 401 asks them to sign in: no one is signed in to a test.
  def assert_refused = assert_includes([401, 403], response.status)

  def reload_controller
    Object.send(:remove_const, :SolosController) if Object.const_defined?(:SolosController, false)
    load Rails.root.join('app/controllers/solos_controller.rb')
  end
end
