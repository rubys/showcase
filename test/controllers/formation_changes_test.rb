require "test_helper"

# Saving a formation may only change what was asked for.
class FormationChangesTest < ActionDispatch::IntegrationTest
  setup do
    @instructor = people(:instructor1)
    @student = people(:student_one)
    @studio = @instructor.studio
    @entry = Entry.create!(lead: @instructor, follow: @student, age: ages(:one), level: levels(:one))
    @heat = Heat.create!(number: 5, entry: @entry, dance: dances(:waltz), category: 'Solo')
    @solo = Solo.create!(heat: @heat, order: 100)
  end

  def dancer(name, type = 'Professional', studio = @studio)
    Person.create!(name: "Dancer, #{name}", type: type, role: 'Both', studio: studio, level: levels(:one), age: ages(:one))
  end

  def join(person, on_floor = true)
    Formation.create!(solo: @solo, person: person, on_floor: on_floor)
  end

  # A studio's own formation: nobody is the couple.
  def of_the_studio
    nobody = Person.nobody
    @heat.update!(entry: Entry.create!(lead: nobody, follow: nobody, instructor: @instructor, age: ages(:one), level: levels(:one)))
  end

  # Open the formation's form as the lists do, and send what a browser would, but for changes.
  def save_form(changes = {}, **query)
    get edit_formation_url(@solo, **query)
    assert_response :success

    page = Nokogiri::HTML5(response.body)
    fields = page.css('#solo-form input, #solo-form select').flat_map do |field|
      next [] if field['disabled'] || field['name'].blank? || %w[submit button file].include?(field['type'])
      next [] if %w[checkbox radio].include?(field['type']) && !field['checked']
      value = field['value']
      if field.name == 'select'
        option = field.at('option[selected]') || field.at('option') or next []
        value = option['value']
      end
      [[field['name'], value.to_s]]
    end.to_h

    post page.at('#solo-form')['action'], params: fields.merge(changes)
    assert_response 302
    @solo.reload
  end

  def on_floor
    @solo.formations.reload.sort_by(&:id).map(&:on_floor)
  end

  test "saving a formation unchanged from a dancer's page keeps who the couple is" do
    sue = dancer('Sue', 'Student')
    [dancer('Al'), sue].each { |person| join(person) }

    save_form({}, primary: sue.id)
    assert_equal @entry, @solo.heat.entry
    assert_equal ['Dancer, Al', 'Dancer, Sue'], @solo.formations.map { |formation| formation.person.name }
    assert_redirected_to person_url(@student)
  end

  test "saving a studio's formation unchanged from a dancer's page keeps it the studio's" do
    of_the_studio
    sue = dancer('Sue', 'Student')
    [@instructor, sue].each { |person| join(person) }

    entry = @heat.entry
    save_form({}, primary: sue.id)
    assert_equal entry, @solo.heat.entry
    assert_equal [@instructor, sue], @solo.formations.map(&:person)
    assert_redirected_to studio_url(@studio)

    delete solo_url(@solo, primary: 0)
    assert_redirected_to studio_url(@studio)
  end
end
