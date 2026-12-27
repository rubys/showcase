require "test_helper"

# Rails keeps only the last before_action of a given name, so a controller that
# permits site owners twice must not have the second call replace the first.
class PermitSiteOwnersTest < ActiveSupport::TestCase
  # Records which check ran, in place of making it.
  def controller_at(trust)
    original = User.method(:trust_level)
    User.define_singleton_method(:trust_level) { trust }
    begin
      Class.new(ApplicationController) do
        def self.name = 'PermittedController'

        permit_site_owners :show, trust_level: 25
        permit_site_owners :edit, trust_level: 50

        %i[show edit index].each { |action| define_method(action) { head :ok unless performed? } }

        private

        def authenticate_user = render(plain: 'user')
        def authenticate_site_owner = render(plain: 'site owner')
        def authenticate_event_owner = render(plain: 'event owner')
      end
    ensure
      User.define_singleton_method(:trust_level, original)
    end
  end

  def checked(trust)
    controller = controller_at(trust)
    %i[show edit index].map do |action|
      _status, _headers, body = controller.action(action).call(Rack::MockRequest.env_for('/'))
      [].tap { |parts| body.each { |part| parts << part } }.join
    end
  end

  test "every permitted action is checked, whatever the trust level" do
    assert_equal ['event owner', 'event owner', 'user'], checked(0)
    assert_equal ['site owner', 'event owner', 'user'], checked(25)
    assert_equal ['site owner', 'site owner', 'user'], checked(50)
  end

  # Loaded at whatever trust level the test database has.
  test "controllers check everything they permit" do
    {
      PeopleController => %w[show individual_scores get_entries new create edit update destroy invoice],
      SolosController => %w[show edit update new create destroy],
      HeatsController => %w[show edit update destroy],
      FormationsController => %w[show new edit update create destroy],
      StudiosController => %w[index show solos invoice student_invoices scores]
    }.each do |controller, actions|
      actions.each do |action|
        instance = controller.new
        instance.action_name = action
        ran = []
        %i[authenticate_user authenticate_site_owner authenticate_event_owner].each do |check|
          instance.define_singleton_method(check) { ran << check }
        end
        controller._process_action_callbacks.select { |callback| callback.kind == :before }.each do |callback|
          own = callback.filter.is_a?(Proc) && callback.filter.source_location.first.end_with?('application_controller.rb')
          next unless own || callback.filter.to_s.start_with?('authenticate_')
          conditions = callback.instance_variable_get(:@if).map { |c| c.match?(instance) }
          exceptions = callback.instance_variable_get(:@unless).map { |c| c.match?(instance) }
          next unless conditions.all? && exceptions.none?
          own ? instance.instance_exec(&callback.filter) : instance.send(callback.filter)
        end
        assert_equal 1, ran.length, "#{controller}##{action} is checked by #{ran.inspect}"
      end
    end
  end
end
