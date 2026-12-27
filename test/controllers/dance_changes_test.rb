require "test_helper"

class DanceChangesTest < ActionDispatch::IntegrationTest
  setup do
    Event.current.update!(heat_cost: 30, dance_limit: 10, include_open: true, include_closed: true)
    @first, @second = 2.times.map { |i| Category.create!(name: "Dance Test #{i}", order: 9001 + i) }
    @dance = Dance.create!(name: "Test Waltz", order: 9001, closed_category: @first)
    # As a category of routines, or one for professionals, makes.
    @copy = Dance.create!(name: "Test Waltz", order: -9001, closed_category: @second)
    @entry = heats(:one).entry
  end

  test "a dance has a price of its own" do
    patch dance_url(@dance), params: { dance: { name: "Test Waltz", cost_override: "12.50" } }
    assert_redirected_to dances_url
    assert_equal 12.5, @dance.reload.cost_override
    assert_equal 12.5, @copy.reload.cost_override
    get edit_dance_url(@dance)
    assert_select "input[name='dance[cost_override]'][value='12.50']"

    patch dance_url(@dance), params: { dance: { name: "Test Waltz", cost_override: "" } }
    assert_nil @dance.reload.cost_override
  end

  test "hidden copies of a dance follow its name and limit, but keep their category" do
    patch dance_url(@dance), params: { dance: { name: "Test Slow Waltz", limit: "3", closed_category_id: @first.id } }
    assert_equal ["Test Slow Waltz", 3, @second.id], @copy.reload.values_at(:name, :limit, :closed_category_id)
  end

  test "a multi-dance's splits aren't taken for copies of a dance" do
    split = Dance.create!(name: "Test Waltz", order: -9002, heat_length: 2)
    patch dance_url(@dance), params: { dance: { name: "Test Slow Waltz" } }
    assert_equal "Test Waltz", split.reload.name
  end

  test "a dance that can't be saved leaves its copies alone" do
    Dance.create!(name: "Test Tango", order: 9002)
    patch dance_url(@dance), params: { dance: { name: "Test Tango" } }
    assert_response :unprocessable_content
    assert_equal "Test Waltz", @copy.reload.name
  end

  test "removing a dance removes its hidden copies" do
    heat = Heat.create!(number: 0, entry: @entry, dance: @copy, category: "Closed")
    delete dance_url(@dance)
    assert_redirected_to dances_url
    assert_not Dance.exists?(@copy.id)
    assert_not Heat.exists?(heat.id)
  end

  test "each heat is counted once in the totals" do
    Heat.create!(number: 901, entry: @entry, dance: @dance, category: "Closed")
    Heat.create!(number: 902, entry: @entry, dance: @copy, category: "Closed")
    get dances_url
    tables = css_select("table")
    single = Heat.where(number: 1.., dance: Dance.where(heat_length: nil))
    assert_equal single.count, tables.first.css("tbody tr:last-child td")[0].text.to_i
    assert_equal single.distinct.count([:dance_id, :number].then { |d, n| "dance_id || ' ' || number" }), tables.first.css("tbody tr:last-child td")[1].text.to_i
  end

  test "hidden copies aren't in the arrangement" do
    get form_dances_url
    assert_select "#grid div", text: "Test Waltz", count: 1
  end

  test "a category only suggests the solo category that all of its dances have" do
    third = Category.create!(name: "Dance Test 2", order: 9003)
    @dance.update!(solo_category: @second)
    Dance.create!(name: "Test Tango", order: 9002, closed_category: @first, solo_category: third)
    get new_dance_url
    suggested = JSON.parse(css_select("#dance-form").first["data-affinities"])[@first.id.to_s]
    assert_equal @first.id, suggested["dance_closed_category_id"]
    assert_not_includes suggested.keys, "dance_solo_category_id"
  end

  test "a dance that's the second of a solo can be removed" do
    solo = solos(:one)
    solo.update_columns(combo_dance_id: @dance.id)
    delete dance_url(@dance)
    assert_redirected_to dances_url
    assert_nil solo.reload.combo_dance_id
  end

  test "the form for a hidden copy is that of the dance" do
    get edit_dance_url(@copy)
    assert_redirected_to edit_dance_url(@dance)
  end

  test "the form for a multi-dance or one of its splits is the multi-dance's" do
    multi = Dance.create!(name: "Test Two Dance", order: 9002, heat_length: 2)
    split = Dance.create!(name: "Test Two Dance", order: -9002, heat_length: 2)
    [multi, split].each do |dance|
      get edit_dance_url(dance)
      assert_redirected_to edit_multi_url(multi)
    end
  end
end
