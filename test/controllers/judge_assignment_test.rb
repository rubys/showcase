require "test_helper"

# Which judge is to look at which couples, and what's left alone once judging has begun.
class JudgeAssignmentTest < ActionDispatch::IntegrationTest
  setup do
    Score.delete_all
    Solo.destroy_all
    Heat.destroy_all
    Person.where(type: 'Judge').destroy_all
    Category.update_all(use_category_scoring: false, ballrooms: nil)
    @event = Event.current
    @event.update!(assign_judges: 1, student_judge_assignments: false, ballrooms: 1)

    @category = categories(:one)
    @dance = Dance.create!(name: 'Assigned Waltz', order: 9001, closed_category: @category, open_category: categories(:two))
    @ann, @bob = %w[Ann Bob].map { |name| Person.create!(name: "Judge, #{name}", type: 'Judge', studio: studios(:one)) }
    @teachers = Array.new(6) { |i| Person.create!(name: "Teacher, T#{i}", type: 'Professional', role: 'Leader', back: 900 + i, studio: studios(:one)) }
    @students = Array.new(6) { |i| Person.create!(name: "Student, S#{i}", type: 'Student', role: 'Both', back: 950 + i, studio: studios(:one), level: levels(:one), age: ages(:one)) }
  end

  test "heats without a judge are listed unless their own category is scored as a whole" do
    score_by_category
    open = heat(1, @teachers[0], @students[0], category: 'Open')
    uncategorized = heat(2, @teachers[0], @students[0], dance: Dance.create!(name: 'Open Only', order: 9002, open_category: categories(:two)), category: 'Open')
    heat(3, @teachers[0], @students[0])

    get judge_heatlist_path(@ann)

    assert_equal [open, uncategorized].map(&:id), unassigned
  end

  private

  # The Schedule button also gives couples a judge if they have none
  def schedule
    post schedule_heats_path
    assert_redirected_to heats_path
  end

  def heat(number, lead, follow, dance: @dance, category: 'Closed', ballroom: nil)
    entry = Entry.find_by(lead: lead, follow: follow) ||
      Entry.create!(lead: lead, follow: follow, instructor: lead.type == 'Student' ? @teachers[5] : nil, age: ages(:one), level: levels(:one))
    Heat.create!(number: number, entry: entry, dance: dance, category: category, ballroom: ballroom)
  end

  def assign
    post assign_judges_person_path(@ann)
    assert_redirected_to person_path(@ann)
  end

  def judges(number) = Score.joins(:heat).where(heats: { number: number }).pluck(:judge_id)

  def dancing(judge, dancer) = judge.update!(exclude_id: dancer.id)

  def ballroom(judge, room) = Judge.create!(person: judge, ballroom: room)

  def score_by_category(category = @category)
    @event.update!(student_judge_assignments: true)
    category.update!(use_category_scoring: true)
  end

  def category_score(student, judge, **marks)
    Score.create!(heat_id: -@category.id, person: student, judge: judge, **marks)
  end

  def unassigned
    css_select('tr[id^=heat_]').select { |row| row['class'].to_s.include?('text-red') }.map { |row| row['id'][/\d+/].to_i }
  end
end
