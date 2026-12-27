require "test_helper"

# What saving packages, options and prices does to what isn't in the form, or wasn't changed.
class BillableChangesTest < ActionDispatch::IntegrationTest
  setup do
    @package = billables(:one)
    @option = billables(:two)
    @student = people(:Kathryn)
  end

  test "the size of an option's tables is only that" do
    get tables_url(option_id: @option.id)
    form = css_select("form[action='#{billable_path(@option)}']").first
    assert_equal [ '_method', 'billable[table_size]' ], form.css('input').map { |input| input['name'] }

    patch billable_url(@option), params: { billable: { table_size: '7' } }

    assert_equal 7, @option.reload.table_size
    assert_equal [ @package ], @option.option_included_by.map(&:package)
  end

  test "unchecking still takes an option out of a package" do
    patch billable_url(@option), params: { billable: { type: 'Option', name: @option.name, price: 1, packages: { @package.id => '0' } } }
    assert_empty @option.reload.option_included_by

    patch billable_url(@package), params: { billable: { type: 'Student', name: @package.name, price: 1, options: { @option.id => '1' } } }
    assert_equal [ @package ], @option.reload.option_included_by.map(&:package)

    patch billable_url(@package), params: { billable: { type: 'Student', name: @package.name, price: 1, options: { @option.id => '0' } } }
    assert_empty @option.reload.option_included_by
  end

  test "a new package that's refused is still one" do
    post billables_url, params: { billable: { type: 'Student', name: @package.name, price: '5', options: { @option.id => '1' } } }

    assert_response :unprocessable_content
    assert_select 'h1', 'New package'
    assert_select 'select[name="billable[type]"] option[selected]', 'Student'
    assert_select 'input[type=hidden][name="billable[type]"]', false
    assert_select "input[type=checkbox][name='billable[options][#{@option.id}]'][checked]"
  end

  test "a change that's refused keeps what was checked" do
    other = Billable.create!(type: 'Option', name: 'Dinner', price: 1, order: 9)

    patch billable_url(@package), params: { billable: { type: 'Student', name: '', price: '5', options: { @option.id => '0', other.id => '1' } } }

    assert_response :unprocessable_content
    assert_select "input[type=checkbox][name='billable[options][#{other.id}]'][checked]"
    assert_select "input[type=checkbox][name='billable[options][#{@option.id}]'][checked]", false
  end

  test "an age's discount may be for solos only" do
    age = ages(:A)
    AgeCost.where.not(age: age).destroy_all

    post update_age_costs_billables_url, params: { age: { age.id => { age_id: age.id, heat_cost: '', solo_cost: '5', multi_cost: '' } } }

    assert_equal [ [ age.id, nil, 5, nil ] ], AgeCost.pluck(:age_id, :heat_cost, :solo_cost, :multi_cost)

    post update_age_costs_billables_url, params: { age: { age.id => { age_id: age.id, heat_cost: '', solo_cost: '', multi_cost: '' } } }

    assert_empty AgeCost.all
  end

  test "someone without a package doesn't have it" do
    Person.update_all(package_id: nil)
    PersonOption.destroy_all
    everyone = Person.where.not(id: 0)

    assert_equal everyone.where(type: 'Student').ids.sort, @package.missing.ids.sort
    assert_equal everyone.ids.sort, @option.missing.map(&:id).sort

    @student.update_columns(package_id: @package.id)

    assert_not_includes @package.missing, @student
    assert_not_includes @option.missing, @student
  end

  test "who has a package can be saved when nobody can" do
    package = Billable.create!(type: 'DJ', name: 'DJ', price: 1, order: 9)

    post people_billable_url(package)

    assert_redirected_to settings_event_index_path(tab: 'Prices')
  end

  test "says whether people were added to a package or changed" do
    Person.update_all(package_id: nil)

    post people_billable_url(@package), params: { person: { @student.id => '1' } }
    assert_equal '1 student added to Full Package package', flash[:notice]

    other = Billable.create!(type: 'Student', name: 'Other', price: 1, order: 9)
    post people_billable_url(other), params: { person: { @student.id => '1' } }
    assert_equal '1 student changed in Other package', flash[:notice]

    post people_billable_url(other), params: { person: { @student.id => '0' } }
    assert_equal '1 student removed from Other package', flash[:notice]
  end

  test "moving a price without Turbo goes back to them" do
    other = Billable.create!(type: 'Option', name: 'Dinner', price: 1, order: 9)

    post drop_billables_url, params: { source: other.id, target: @option.id, id: 'billable-options' }

    assert_redirected_to billables_url
    assert_operator other.reload.order, :<, @option.reload.order
  end

  test "the names beside whom to invoice choose it" do
    get settings_event_index_url(tab: 'Prices')

    %w[A P].each do |studio|
      id = css_select("input[name='event[proam_studio_invoice]'][value=#{studio}]").first['id']
      assert_select "label[for=#{id}]"
    end
  end
end
