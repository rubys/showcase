require "test_helper"

class AgeDiscountInvoiceTest < ActionDispatch::IntegrationTest
  setup do
    Event.current = nil
    Event.sole.update!(track_ages: true, heat_cost: 25, solo_cost: 55, multi_cost: 40)
    Event.current = nil

    @studio = Studio.create!(name: 'Discounted')
    teacher = Person.create!(name: 'Teacher, Test', type: 'Professional', studio: @studio, role: 'Leader')
    student = Person.create!(name: 'Student, Test', type: 'Student', studio: @studio, role: 'Follower', level: levels(:one), age: ages(:one))
    entry = Entry.create!(lead: teacher, follow: student, age: ages(:one), level: levels(:one))
    dance = Dance.create!(name: 'Priced', order: 999)
    %w[Closed Solo Multi].each_with_index { |category, i| Heat.create!(number: 900 + i, entry: entry, dance: dance, category: category) }

    AgeCost.delete_all
  end

  # What's charged in all, and beside each kind of heat.
  def charged
    get invoice_studio_url(@studio)
    assert_response :success
    lines = css_select('tr').map { |row| row.css('td').map { |cell| cell.text.strip } }.select { |cells| cells[1] == 'Priced' }
    invoice = Class.new(ApplicationController) { include Printable; def total(studio) = generate_invoice([studio]).then { @invoices[studio][:total_cost] } }
    [invoice.new.total(@studio).to_f, lines.to_h { |cells| [cells.first, cells.last] }]
  end

  test "heats, solos and multi-dances each have the price for the age" do
    AgeCost.create!(age: ages(:one), heat_cost: 10, solo_cost: 20, multi_cost: 30)

    assert_equal [60.0, { 'Closed' => '10.00', 'Multi' => '30.00', 'Solo' => '20.00' }], charged
  end

  test "what an age has no price for costs what it does for everyone" do
    AgeCost.create!(age: ages(:one), heat_cost: 10)

    assert_equal [105.0, { 'Closed' => '10.00', 'Multi' => '40.00', 'Solo' => '55.00' }], charged
  end
end
