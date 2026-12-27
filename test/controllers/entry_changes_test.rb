require "test_helper"

# Saving an entry may only change what was asked for.
class EntryChangesTest < ActionDispatch::IntegrationTest
  setup do
    @instructor = people(:instructor1)
    @student = people(:student_one)
    @level = levels(:one)
    @entry = Entry.create!(lead: @instructor, follow: @student, age: ages(:one), level: @level)
  end

  # Open the entry's form, and send what a browser would, but for changes.
  def save_form(entry = @entry, changes = {})
    get edit_entry_url(entry, primary: [entry.lead_id, entry.follow_id].include?(@student.id) ? @student.id : entry.lead_id)
    assert_response :success

    form = Nokogiri::HTML5(response.body).at('#entry-form')
    fields = form.css('input, select').flat_map do |field|
      next [] if field['disabled'] || field['name'].blank? || %w[submit button].include?(field['type'])
      next [] if %w[checkbox radio].include?(field['type']) && !field['checked']
      value = field['value']
      if field.name == 'select'
        option = field.at('option[selected]') || field.at('option') or next []
        value = option['value']
      end
      [[field['name'], value.to_s]]
    end.to_h

    post form['action'], params: fields.merge(changes)
    assert_response 302
  end

  def changed(level)
    patch entry_url(@entry), params: {
      entry: { primary: @student.id, partner: @instructor.id, age: @entry.age_id, level: level.id }
    }
    assert_response 302
    Entry.find_by!(lead: @instructor, follow: @student, level: level)
  end

  test "changing the level keeps solos" do
    heat = Heat.create!(number: 5, entry: @entry, dance: dances(:waltz), category: 'Solo')
    solo = Solo.create!(heat: heat, order: 100)

    assert_equal changed(levels(:two)), heat.reload.entry
    assert_equal heat, solo.reload.heat
  end

  test "changing the level of an entry without heats" do
    assert_empty changed(levels(:two)).heats
  end

  test "changing the level keeps heat numbers" do
    heat = Heat.create!(number: 5, entry: @entry, dance: dances(:waltz), category: 'Closed')
    changed(levels(:two))
    assert_equal 5, heat.reload.number
  end

  test "saving a form unchanged keeps heats in split competitions" do
    whole = Dance.create!(name: 'Split Waltz', order: 90, heat_length: 1, multi_category: categories(:one))
    part = Dance.create!(name: 'Split Waltz', order: -90, heat_length: 1, multi_category: categories(:one))
    heat = Heat.create!(number: 5, entry: @entry, dance: part, category: 'Multi')

    save_form
    assert Heat.exists?(heat.id)
    assert_equal [part.id, 5], [heat.reload.dance_id, heat.number]
    assert_equal 0, @entry.heats.where(dance: whole).count
  end

  test "a split competition can still be dropped from the form" do
    whole = Dance.create!(name: 'Split Waltz', order: 90, heat_length: 1, multi_category: categories(:one))
    part = Dance.create!(name: 'Split Waltz', order: -90, heat_length: 1, multi_category: categories(:one))
    heat = Heat.create!(number: 0, entry: @entry, dance: part, category: 'Multi')

    save_form @entry, "entry[entries][Multi][#{whole.id}]" => '0'
    assert_not Heat.exists?(heat.id)
  end

  test "saving a form unchanged keeps the instructor of a student couple" do
    lead = Person.create!(name: 'Leader, Student', type: 'Student', studio: @student.studio, role: 'Leader', level: @level, age: ages(:one))
    elsewhere = Person.create!(name: 'Teacher, Other', type: 'Professional', studio: Studio.create!(name: 'Not Paired', tables: 0), role: 'Both')
    entry = Entry.create!(lead: lead, follow: @student, instructor: elsewhere, age: ages(:one), level: @level)

    save_form entry
    assert_equal elsewhere.id, Entry.find(entry.id).instructor_id
  end

  test "saving a form unchanged keeps the age when ages are not tracked" do
    Event.current.update!(track_ages: false)
    @entry.update!(age: ages(:two))

    save_form
    assert_equal ages(:two).id, Entry.find(@entry.id).age_id
  end

  test "saving a form unchanged leaves the studio to be billed as it was" do
    @instructor.update!(studio: studios(:two))

    save_form
    assert_nil Entry.find(@entry.id).studio_id
  end

  test "saving a form unchanged keeps the level of a professional couple" do
    Event.current.update!(pro_heats: true)
    follow = Person.create!(name: 'Follower, Pro', type: 'Professional', studio: @instructor.studio, role: 'Follower')
    entry = Entry.create!(lead: @instructor, follow: follow, age: ages(:one), level: Level.order(:id).first)

    save_form entry
    assert_equal Level.order(:id).first.id, Entry.find(entry.id).level_id
  end

  test "saving a form unchanged keeps closed heats when only open ones are offered" do
    heat = Heat.create!(number: 5, entry: @entry, dance: dances(:waltz), category: 'Closed')
    Event.current.update!(include_closed: false)

    save_form
    assert_equal [[heat.id, 5, 'Closed']], @entry.heats.reload.pluck(:id, :number, :category)

    save_form @entry, "entry[entries][Open][#{dances(:waltz).id}]" => '0'
    assert_equal(-5, heat.reload.number)
  end
end
