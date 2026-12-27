require "test_helper"

class PaymentInvoiceTest < ActionDispatch::IntegrationTest
  setup do
    Event.current = nil
    @studio = Studio.create!(name: 'Paying')
    package = Billable.create!(type: 'Student', name: 'Everything', price: 450, order: 99)
    @payer = student('Payer, Test', package)
    @other = student('Another, Test', package)
    @payer.payments.create!(amount: 1050, date: '2026-06-02')
  end

  def student(name, package)
    Person.create!(name: name, type: 'Student', studio: @studio, role: 'Follower', level: levels(:one), age: ages(:one), package: package)
  end

  def amounts
    get invoice_person_url(@payer)
    assert_response :success
    css_select('tr').map { |row| row.css('th, td').map { |cell| cell.text.strip } }.
      select { |cells| cells.first.to_s =~ /\ATotal|Payment:\z|\ABalance/ }
  end

  test "payments are taken off once when someone pays for others too" do
    @other.update!(invoice_to: @payer)

    assert_equal [['Total:', '$450.00'], ['Total:', '$450.00'], ['Total for everyone:', '$900.00'],
      ['Jun 02, 2026 Payment:', '-$1,050.00'], ['Balance Due:', '-$150.00']], amounts
  end

  test "payments are taken off for someone who pays only for themselves" do
    assert_equal [['Total:', '$450.00'], ['Jun 02, 2026 Payment:', '-$1,050.00'], ['Balance Due:', '-$600.00']], amounts
  end
end
