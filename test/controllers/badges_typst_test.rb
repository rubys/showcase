require "test_helper"

# The data that back numbers and labels are printed from has the people that the pages show.
class BadgesTypstTest < ActionDispatch::IntegrationTest
  def people(url)
    get url
    assert_response :success
    assert_equal 'application/vnd.typst+json', response.media_type
    @files = JSON.parse(response.body).transform_values { |content| Base64.strict_decode64(content) }
    JSON.parse(@files['data.json'])['people']
  end

  test "back numbers are for those who have one, in order" do
    Person.update_all(back: nil)
    Person.where(type: 'Professional').first.update_columns(back: 101)
    Person.where(type: 'Student').first.update_columns(back: 7)

    listed = people(back_numbers_people_url(format: :typst))
    assert_equal Person.where.not(back: nil).order(:back).map { |person| [person.back, person.display_name, person.type == 'Professional'] },
      listed.map { |person| person.values_at('back', 'name', 'professional') }
    assert_equal [false, true], listed.map { |person| person['professional'] }
    assert_includes @files.keys, 'arthur-murray-dance-studio.png'
  end

  test "labels have what the page has" do
    listed = people(labels_people_url(format: :typst))
    get labels_people_url

    shown = css_select('div.my-6').map { |label| label.css('div').map { |line| line.text.strip }.reject(&:empty?) }
    assert_not_empty shown
    assert_equal shown, listed.map { |person| person.values_at('name', 'studio', 'back', 'staff').compact.map(&:to_s) }
    assert listed.last['staff'], "event staff are at the end"
  end
end
