require "test_helper"

# Saving a solo, or putting solos in order, may only change what was asked for.
class SoloChangesTest < ActionDispatch::IntegrationTest
  setup do
    @instructor = people(:instructor1)
    @student = people(:student_one)
    @entry = Entry.create!(lead: @instructor, follow: @student, age: ages(:one), level: levels(:one))
    @heat = Heat.create!(number: 5, entry: @entry, dance: dances(:waltz), category: 'Solo')
    @solo = Solo.create!(heat: @heat, order: 100)
  end

  def professionals
    { lead: 'Leader', follow: 'Follower' }.transform_values do |role|
      Person.create!(name: "Pro, #{role}", type: 'Professional', role: role, studio: @instructor.studio)
    end
  end

  # Open the solo's form, and send what a browser would, but for changes.
  def save_form(solo = @solo, changes = {}, **query)
    entry = solo.heat.entry
    person = [entry.lead, entry.follow].find { |dancer| dancer.type == 'Student' } || entry.lead
    get edit_solo_url(solo, primary: person.id, **query)
    assert_response :success

    page = Nokogiri::HTML5(response.body)
    fields = page.css('#solo-form input, #solo-form select, input[form=solo-form]').flat_map do |field|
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
    solo.reload
  end

  test "saving a form unchanged keeps the instructor of two students" do
    first = Person.create!(name: 'Aardvark, Al', type: 'Professional', role: 'Both', studio: @student.studio)
    assert_operator first.display_name, :<, @instructor.display_name
    leader = Person.create!(name: 'Leader, Lee', type: 'Student', role: 'Leader', studio: @student.studio, level: levels(:one), age: ages(:one))
    entry = Entry.create!(lead: leader, follow: @student, instructor: @instructor, age: ages(:one), level: levels(:one))
    @heat.update!(entry: entry)

    assert_equal entry, save_form.heat.entry
  end

  test "saving a form unchanged keeps a partner from a studio that isn't paired" do
    away = Studio.create!(name: 'Far Away', tables: 0)
    other = Person.create!(name: 'Away, Ann', type: 'Professional', role: 'Follower', studio: away)
    leader = Person.create!(name: 'Leader, Lee', type: 'Student', role: 'Leader', studio: @student.studio, level: levels(:one), age: ages(:one))
    entry = Entry.create!(lead: leader, follow: other, age: ages(:one), level: levels(:one))
    @heat.update!(entry: entry)

    assert_equal entry, save_form.heat.entry
  end

  test "saving a form unchanged keeps the level of two professionals" do
    Event.current.update!(pro_heats: true)
    entry = Entry.create!(**professionals, age: ages(:one), level: levels(:one))
    @heat.update!(entry: entry)

    assert_equal entry, save_form.heat.entry
  end

  test "saving a form unchanged keeps a level that isn't offered for solos" do
    first, last = Level.order(:id).to_a.values_at(0, -1)
    Event.current.update!(solo_level: last)
    @entry.update!(level: first)

    assert_equal @entry, save_form.heat.entry
  end

  test "saving a form unchanged keeps the age when ages aren't tracked" do
    Event.current.update!(track_ages: false)
    entry = Entry.create!(lead: @instructor, follow: @student, age: ages(:two), level: levels(:one))
    @heat.update!(entry: entry)

    assert_equal entry, save_form.heat.entry
  end

  test "saving a form opened for nobody in particular keeps the student" do
    Person.nobody.update_columns(type: 'Student')
    get edit_solo_url(@solo)

    assert_select "#solo_primary[value='#{@student.id}']"
    assert_select "#solo_partner option[selected][value='#{@instructor.id}']"
  end

  test "changing the level keeps who is billed" do
    @entry.update!(studio: studios(:two))
    save_form(@solo, { 'solo[level]' => levels(:two).id })

    assert_equal [levels(:two), studios(:two)], [@solo.heat.entry.level, @solo.heat.entry.studio]
  end

  test "saving a form unchanged leaves a solo in its dance's own category" do
    Category.create!(name: 'Routines', order: 90, routines: true)
    category = @solo.heat.dance_category
    assert_nil save_form.category_override

    # A dance that isn't in the agenda isn't a routine either
    @heat.dance.update!(solo_category: nil)
    assert_nil save_form.category_override

    @heat.dance.update!(solo_category: category)
    assert_equal category, @solo.reload.heat.reload.dance_category
  end

  test "professionals' solos stay in their own category" do
    Category.create!(name: 'Routines', order: 90, routines: true)
    Event.current.update!(pro_heats: true)
    pro = Category.create!(name: 'Pro Solos', order: 91, pro: true)
    @heat.dance.update!(pro_solo_category: pro)
    @heat.update!(entry: Entry.create!(**professionals, age: ages(:one), level: levels(:one)))

    assert_equal pro, save_form.heat.reload.dance_category
  end

  test "a solo with a category of its own still has it to choose for another dance" do
    @solo.update!(category_override: categories(:two))
    post agenda_dances_url, params: { id: dances(:tango).id, solo: true, solo_id: @solo.id }, as: :turbo_stream

    assert_select "#solo_category_override_id option[value='#{categories(:two).id}']"
  end

  test "a routine can be chosen and stays one" do
    routines = Category.create!(name: 'Routines', order: 90, routines: true)
    assert_equal routines, save_form(@solo, { 'solo[category_override_id]' => routines.id }).category_override
    assert_equal routines, save_form.category_override
  end

  test "saving a form unchanged keeps dances that aren't offered" do
    Event.current.update!(agenda_based_entries: true)
    dance = Dance.create!(name: 'Unlisted', order: 90)
    combo = Dance.create!(name: 'Unlisted Too', order: 91)
    @heat.update!(dance: dance)
    @solo.update!(combo_dance: combo)

    save_form
    assert_equal [dance, combo], [@heat.reload.dance, @solo.combo_dance]
  end

  test "saving a form unchanged keeps a part of a dance that's split" do
    Event.current.update!(agenda_based_entries: true)
    part = Dance.create!(name: dances(:waltz).name, order: -90)
    @heat.update!(dance: part)

    save_form
    assert_equal part, @heat.reload.dance
  end

  test "a category can be chosen from a form opened from a heat" do
    Event.current.update!(agenda_based_entries: true)
    part = Dance.create!(name: dances(:waltz).name, order: -90, solo_category: categories(:two))

    save_form(@solo, { 'solo[dance_id]' => part.id }, heat: 5)
    assert_equal part, @heat.reload.dance
    assert_select "select[name='heat[dance_id]']", 0
    save_form(@solo, {}, heat: 5)
    assert_equal part, @heat.reload.dance
  end

  test "saving a form unchanged keeps a dance whose parts are in the agenda" do
    Event.current.update!(agenda_based_entries: true)
    dance = Dance.create!(name: 'Split', order: 90)
    [categories(:one), categories(:two)].each_with_index { |category, i| Dance.create!(name: 'Split', order: -90 - i, solo_category: category) }
    @heat.update!(dance: dance)

    save_form
    assert_equal dance, @heat.reload.dance
  end

  # Three more: one that isn't scheduled, one that's scratched, and one after them
  def more_solos
    @new, @scratched, @last = [0, -6, 7].each_with_index.map do |number, index|
      heat = Heat.create!(number: number, entry: @entry, dance: dances(:waltz), category: 'Solo')
      Solo.create!(heat: heat, order: 101 + index)
    end
  end

  def numbers = [@solo, @new, @scratched, @last].map { |solo| solo.reload.heat.reload.number }

  test "sorting solos leaves those without a heat number as they are" do
    more_solos
    all = Solo.all.to_h { |solo| [solo.id, solo.heat.number] }

    [sort_level_solos_url, sort_gap_solos_url].each do |url|
      post url
      assert_equal all.values.sort, Heat.where(id: Solo.select(:heat_id)).map(&:number).sort
      assert_equal [0, -6], numbers[1, 2]
    end
  end

  test "dragging a solo leaves those without a heat number as they are" do
    more_solos
    post drop_solos_url, params: { source: @solo.id, target: @last.id }

    assert_equal [@new, @scratched, @last, @solo], Solo.ordered.where(id: [@solo, @new, @scratched, @last]).to_a
    assert_equal [7, 0, -6, 5], numbers
  end

  test "max gap keeps solos on their side of a break" do
    more_solos
    dances(:waltz).solo_category.update!(split: '3')
    later = Solo.ordered.select { |solo| solo.heat.dance_category&.base_category == dances(:waltz).solo_category }.drop(3)
    # The last to be made goes first
    @last.update!(order: -1)
    first = Solo.ordered.select { |solo| solo.heat.dance_category&.base_category == dances(:waltz).solo_category }.first(3)

    post sort_gap_solos_url
    now = Solo.ordered.select { |solo| solo.heat.dance_category&.base_category == dances(:waltz).solo_category }.first(3)
    assert_not_empty later
    assert_equal first.map(&:id).sort, now.map(&:id).sort
  end

  test "a studio's solos has everyone in a formation in its table" do
    dancer = Person.create!(name: 'Third, Theo', type: 'Student', role: 'Leader', studio: @student.studio, level: levels(:one), age: ages(:one))
    Formation.create!(solo: @solo, person: dancer, on_floor: true)

    get solos_studio_url(@student.studio)
    assert_select "tr#solo_#{@solo.id} td a", text: dancer.display_name
  end

  test "saving a solo from a studio's solos goes back there" do
    list = solos_studio_path(@student.studio)
    get list
    query = css_select("tr#solo_#{@solo.id} form input[type=hidden]").to_h { |field| [field['name'].to_sym, field['value']] }

    save_form(@solo, {}, **query)
    assert_redirected_to list
  end
end
