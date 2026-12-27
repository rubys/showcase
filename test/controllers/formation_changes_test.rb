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

  test "saving a studio's formation unchanged keeps credit only" do
    of_the_studio
    join(@instructor, false)
    save_form
    assert_equal [false], on_floor
  end

  test "saving a studio's formation unchanged keeps instructors on the floor" do
    of_the_studio
    @heat.entry.update_columns(instructor_id: nil)
    join(@instructor)
    save_form
    assert_equal [true], on_floor
  end

  test "saving a formation of professionals unchanged keeps them on the floor" do
    Event.current.update!(pro_heats: true)
    @heat.update!(entry: Entry.create!(lead: @instructor, follow: dancer('Fay'), age: ages(:one), level: levels(:one)))
    join(dancer('Al'))
    save_form
    assert_equal [true], on_floor
  end

  test "saving a formation unchanged keeps some on the floor and some not" do
    join(dancer('Al'))
    join(dancer('Bo'), false)
    save_form
    assert_equal [true, false], on_floor
  end

  test "instructors can be put on the floor and taken off" do
    join(dancer('Al'))
    join(dancer('Bo'), false)
    save_form({ 'solo[on_floor]' => '0' })
    assert_equal [false, false], on_floor
    save_form
    assert_equal [false, false], on_floor
    save_form({ 'solo[on_floor]' => '1' })
    assert_equal [true, true], on_floor
  end

  test "saving a studio's formation unchanged keeps its level" do
    of_the_studio
    assert_operator levels(:one).id, :<, Level.maximum(:id)
    join(@instructor)

    entry = @heat.entry
    assert_equal entry, save_form.heat.entry
  end

  test "someone who was added twice is listed once" do
    2.times { join(@instructor) }
    get edit_formation_url(@solo)
    assert_select "#solo-form select[name^='solo[formation]']", 1
  end

  test "saving a formation unchanged keeps who and what is no longer offered" do
    Event.current.update!(agenda_based_entries: true)
    away = Studio.create!(name: 'Far Away', tables: 0)
    @heat.update!(entry: Entry.create!(lead: dancer('Lee', 'Professional', away), follow: @student, age: ages(:one), level: levels(:one)),
      dance: Dance.create!(name: 'Split', order: -90, solo_category: categories(:one)))
    @solo.update!(combo_dance: Dance.create!(name: 'Other', order: -91))
    dancers = [dancer('Al', 'Professional', away), dancer('Sue', 'Student', away)].each { |person| join(person) }
    before = [@heat.entry, @heat.dance, @solo.combo_dance, dancers.map(&:id)]

    save_form
    assert_equal before, [@solo.heat.entry, @solo.heat.dance, @solo.combo_dance, @solo.formations.map(&:person_id)]
  end

  test "dancers stay in the order they were chosen in" do
    dancers = 12.times.map { |i| dancer("Number #{i}", 'Student') }
    post solos_url, params: { solo: { primary: @student.id, partner: @instructor.id, age: ages(:one).id, level: levels(:one).id, dance_id: dances(:waltz).id, combo_dance_id: '',
      formation: dancers.each_with_index.to_h { |person, i| [(i + 1).to_s, person.id] } } }

    assert_equal dancers.map(&:id), Solo.order(:id).last.formations.order(:id).pluck(:person_id)
  end
end
