require "test_helper"

class HostTest < ActiveSupport::TestCase
  setup do
    @near = Host.create!(key: 'NYC', latitude: 1, longitude: 1)
    @far = Host.create!(key: 'CA', latitude: 40, longitude: 100)
    @studio = locations(:one)
  end

  def event(**options) = Showcase.create!({ year: 2027, key: 'new', name: 'New', location: @studio }.merge(options))

  test "a new event goes to the nearest host" do
    assert_equal @near, event.host
  end

  test "or to where its studio is set to go" do
    @studio.update!(region: 'CA')
    assert_equal @far, event.host
  end

  test "but not to one that doesn't take new events" do
    @near.update!(accepts_new: false)
    assert_equal @far, event.host
  end

  test "it goes with the studio's others of the year, though another has since become the default" do
    event
    @near.update!(accepts_new: false)
    assert_equal @near, event(key: 'second', name: 'Second').host
    assert_equal @far, event(year: 2028).host
  end

  test "what the default is doesn't move an event" do
    first = event
    @near.update!(accepts_new: false)
    assert_equal @near, first.reload.host
    assert_equal 'NYC', RegionConfiguration.generate_showcases_data[2027][@studio.key][:region]
  end

  test "setting a studio's region still moves its events" do
    first = event
    @studio.update!(region: 'CA')
    assert_equal @far, first.reload.host
  end

  test "an event on a host that's gone is on the nearest one" do
    first = event
    first.update!(host: Host.create!(key: 'gone', latitude: 1, longitude: 1))
    expected = RegionConfiguration.select_region_for_location(@studio, RegionConfiguration.load_available_regions)
    assert_equal expected, RegionConfiguration.generate_showcases_data[2027][@studio.key][:region]
  end

  test "filling in hosts changes nothing about where events are" do
    Host.delete_all
    before = RegionConfiguration.generate_showcases_data
    2.times { Host.fill }
    assert_equal before, RegionConfiguration.generate_showcases_data
    assert_empty Showcase.where(host_id: nil)
  end

  test "Rails doesn't run on Cloudflare" do
    assert_not Host.new(key: 'cf', kind: 'cloudflare').valid?
    assert Host.new(key: 'cf', kind: 'cloudflare', app: 'moon-river').valid?
  end

  test "a host that has events can't be removed" do
    event
    assert_not @near.destroy
  end
end
