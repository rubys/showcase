require "test_helper"

# The data that invoices are printed from has the amounts that the pages show.
class InvoiceTypstTest < ActionDispatch::IntegrationTest
  def data_for(url)
    get url
    assert_response :success
    assert_equal 'application/vnd.typst+json', response.media_type
    @files = JSON.parse(response.body).transform_values { |content| Base64.strict_decode64(content) }
    JSON.parse(@files['data.json'])
  end

  def entry_prices
    css_select('table:has(td[colspan="7"]) tbody tr:not(:last-child) td:last-child').map { |cell| cell.text.strip }
  end

  test "a studio's invoice" do
    data = data_for invoice_studio_url(studios(:one), format: :typst)
    assert_includes @files.keys, 'main.typ'
    assert_includes @files.keys, 'common.typ'
    assert_includes @files.keys, 'Inter-Regular.ttf'
    invoice = data['invoices'].first

    get invoice_studio_url(studios(:one))
    total = css_select('table').first.css('tr').last.css('th,td').map { |cell| cell.text.strip }
    assert_equal total, ['total', *invoice['people']['total'].values_at('entries', 'dances', 'purchases', 'total')].first(total.length)
    assert_not_empty entry_prices
    assert_equal entry_prices, invoice['entries'].flat_map { |entries| entries['rows'].map { |row| row['amount'] } }
  end

  test "student invoices" do
    data = data_for student_invoices_studio_url(studios(:one), format: :typst)
    students = data['invoices'].first['students']
    assert_not_empty students

    get student_invoices_studio_url(studios(:one))
    assert_equal entry_prices, students.flat_map { |student| student['entries'].flat_map { |entries| entries['rows'].map { |row| row['amount'] } } }
    totals = css_select('table.float-right tr').select { |row| row.text.strip.start_with? 'Total:' }.map { |row| row.at_css('td').text.strip }
    assert_equal totals, students.map { |student| student['total'] }
  end

  test "a student's charges add up to the total, without scratched heats" do
    Event.current.update!(heat_cost: 20, solo_cost: 50, multi_cost: 30)
    student = studios(:one).people.where(type: 'Student')
    listed = Heat.joins(:entry).where(number: 1.., category: ['Open', 'Closed'], entries: { lead_id: student }).or(
      Heat.joins(:entry).where(number: 1.., category: ['Open', 'Closed'], entries: { follow_id: student }))
    assert_operator listed.count, :>, 1
    heat = listed.first
    heat.update_columns(number: -heat.number)
    students = data_for(student_invoices_studio_url(studios(:one), format: :typst))['invoices'].first['students']
    assert_not_empty students
    students.each do |student|
      assert_not_includes student['charges'].map { |charge| charge['name'] }, 'Adjustment'
      amounts = student['charges'].map { |charge| charge['amount'].delete(',').to_d }
      assert_equal student['total'].delete('$,').to_d, amounts.sum
    end
  end

  test "invoices for all studios, and for people" do
    data = data_for invoices_studios_url(format: :typst)
    assert_equal Studio.count, data['summary']['rows'].length
    assert_equal Studio.count, data['invoices'].length

    data_for invoice_person_url(people(:Kathryn), format: :typst)
    data_for instructor_invoice_person_url(people(:Arthur), format: :typst)
  end

  test "each studio's entries have its own prices when all are printed together" do
    Event.current.update! heat_cost: 20
    studios(:one).update! heat_cost: 33
    alone = data_for(invoice_studio_url(studios(:one), format: :typst))['invoices'].first
    amounts = alone['entries'].flat_map { |entries| entries['rows'].map { |row| row['amount'] } }
    assert_includes amounts, '33.00'

    together = data_for(invoices_studios_url(format: :typst))['invoices'].find { |invoice| invoice['title'] == studios(:one).name }
    assert_equal alone, together

    get invoice_studio_url(studios(:one))
    prices = entry_prices
    get invoices_studios_url
    assert_equal prices, entry_prices.each_cons(prices.length).find { |list| list == prices }
  end

  test "a later part of a category has its price" do
    entry = Entry.joins(:heats, :lead).where(people: { studio_id: studios(:one).id }, heats: { category: 'Closed', number: 1.. }).first
    heat = entry.heats.find { |heat| heat.category == 'Closed' && heat.number > 0 }
    category = heat.dance_category.base_category
    category.extensions.destroy_all
    category.update! cost_override: 77, split: '1'
    amounts = lambda do
      data = data_for(invoice_studio_url(studios(:one), format: :typst))
      data['invoices'].first['entries'].flat_map { |entries| entries['rows'].map { |row| row['amount'] } }
    end
    before = amounts.call
    assert_includes before, '77.00'

    category.extensions.create! part: 2, order: 99, start_heat: 1
    assert_equal before, amounts.call

    get invoice_studio_url(studios(:one))
    assert_equal before, entry_prices
  end

  test "makes the PDF with Typst when asked to" do
    skip "Typst isn't installed" unless system('typst', '--version')

    get invoice_studio_url(studios(:one), format: :pdf, typst: true)
    assert_response :success
    assert_equal 'application/pdf', response.media_type
    assert response.body.start_with?('%PDF')
  end
end
