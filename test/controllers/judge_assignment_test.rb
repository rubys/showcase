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

  test "couples in a heat are shared out evenly, and so are all of them" do
    3.times { |i| 5.times { |j| heat(i + 1, @teachers[j], @students[j]) } }

    assign

    Heat.where(number: 1..3).group_by(&:number).each_value do |heats|
      assert_equal [2, 3], Score.where(heat: heats).group(:judge_id).count.values.sort
    end
    assert_equal [7, 8], Score.group(:judge_id).count.values.sort
  end

  test "a judge isn't given couples in a heat they dance in" do
    dancing @ann, @teachers[0]
    2.times { |i| heat(1, @teachers[i], @students[i]) }
    4.times { |i| heat(2, @teachers[i + 1], @students[i + 1]) }

    assign

    assert_equal [@bob.id], judges(1).uniq
    # And has as many as the other in the next, not more to make up for it.
    assert_equal [2, 2], judges(2).tally.values
  end

  test "couples have no judge if everyone who could judge them is dancing" do
    dancing @ann, @teachers[0]
    dancing @bob, @teachers[1]
    3.times { |i| heat(1, @teachers[i], @students[i]) }
    heat(2, @teachers[3], @students[3])

    Timeout.timeout(20) { assign }

    assert_empty judges(1)
    assert_equal 1, judges(2).length
  end

  test "judges stay in their ballroom when only a category has two" do
    @category.update!(ballrooms: 2)
    ballroom @ann, 'A'
    ballroom @bob, 'B'
    professional = heat(1, @teachers[0], @students[0])
    student = heat(1, @students[1], @students[2])

    assign

    assert_equal [@ann.id], professional.scores.pluck(:judge_id)
    assert_equal [@bob.id], student.scores.pluck(:judge_id)
  end

  test "judges stay in their ballroom in a third one" do
    @category.update!(ballrooms: 5)
    @event.update!(ballrooms: 2)
    ballroom @ann, 'C'
    ballroom @bob, 'B'
    in_c = heat(1, @teachers[0], @students[0], ballroom: 'C')
    in_b = heat(1, @teachers[1], @students[1], ballroom: 'B')

    assign

    assert_equal [@ann.id], in_c.scores.pluck(:judge_id)
    assert_equal [@bob.id], in_b.scores.pluck(:judge_id)
  end

  test "assignments stay if there's nobody to assign" do
    given = Score.create!(heat: heat(1, @teachers[0], @students[0]), judge: @ann)
    [@ann, @bob].each { |judge| Judge.create!(person: judge, present: false) }

    assign

    assert_equal "No judges are marked as present.", flash[:alert]
    assert Score.exists?(given.id)
  end

  test "a comment that was taken back doesn't count as judging" do
    given = Score.create!(heat: heat(1, @teachers[0], @students[0]), judge: @ann, comments: ' ')

    post reset_assignments_person_path(@ann)

    assert_not Score.exists?(given.id)
  end

  test "marks for a whole category are kept when judges are assigned again" do
    score_by_category
    heat(1, @teachers[0], @students[0])
    heat(1, @students[1], @students[2])
    heat(1, @teachers[3], @students[3])
    marked = category_score(@students[0], @ann, value: 'G')
    partner = category_score(@students[1], @ann, good: 'F')
    also = category_score(@students[2], @ann)
    @ann.create_judge!(present: false)

    assign

    assert_equal 'G', marked.reload.value
    assert_equal 'F', partner.reload.good
    # Those who dance with each other keep the same judge.
    assert Score.exists?(also.id)
    assert_equal [[@students[3].id, @bob.id]], Score.category_scores.where.not(id: [marked, partner, also]).pluck(:person_id, :judge_id)
  end

  test "resetting clears a category's assignments, but not its marks" do
    score_by_category
    2.times { |i| heat(1, @teachers[i], @students[i]) }
    marked = category_score(@students[0], @ann, value: 'G')
    category_score(@students[1], @ann)

    post reset_assignments_person_path(@ann)

    assert_equal [marked.id], Score.pluck(:id)
  end

  test "a heat has a judge if its own category isn't scored as a whole" do
    score_by_category
    open = heat(1, @teachers[0], @students[0], category: 'Open')
    uncategorized = heat(2, @teachers[0], @students[0], dance: Dance.create!(name: 'Open Only', order: 9002, open_category: categories(:two)), category: 'Open')
    whole = heat(3, @teachers[0], @students[0])

    assign

    assert_equal 1, open.scores.count
    assert_equal 1, uncategorized.scores.count
    assert_equal 0, whole.scores.count
    assert_equal [@students[0].id], Score.category_scores.pluck(:person_id)
  end

  test "a student who joins those already marked has the judge they have" do
    score_by_category
    heat(1, @students[1], @students[2])
    heat(1, @students[2], @students[3])
    category_score(@students[1], @bob, value: 'G')

    assign

    assert_equal [@bob.id], Score.category_scores.where(person: @students[1..3]).pluck(:judge_id).uniq
    assert_equal 3, Score.category_scores.count
  end

  test "an open category can be scored as a whole" do
    score_by_category categories(:two)
    open = heat(1, @teachers[0], @students[0], category: 'Open')

    assign

    assert_equal 0, open.scores.count
    assert_equal [[-categories(:two).id, @students[0].id]], Score.pluck(:heat_id, :person_id)
  end

  test "heats without a judge are listed unless their own category is scored as a whole" do
    score_by_category
    open = heat(1, @teachers[0], @students[0], category: 'Open')
    uncategorized = heat(2, @teachers[0], @students[0], dance: Dance.create!(name: 'Open Only', order: 9002, open_category: categories(:two)), category: 'Open')
    heat(3, @teachers[0], @students[0])

    get judge_heatlist_path(@ann)

    assert_equal [open, uncategorized].map(&:id), unassigned
  end

  test "couples entered late go to a judge who isn't dancing" do
    dancing @ann, @teachers[0]
    heat(1, @teachers[0], @students[0])
    assign
    late = heat(1, @teachers[1], @students[1])

    schedule

    assert_equal [@bob.id], late.scores.pluck(:judge_id)
  end

  test "couples entered late go to a judge in their ballroom" do
    @event.update!(ballrooms: 2)
    ballroom @ann, 'A'
    ballroom @bob, 'B'
    heat(1, @students[1], @students[2])
    assign
    late = heat(1, @students[3], @students[4])

    schedule

    assert_equal [@bob.id], late.scores.pluck(:judge_id)
  end

  test "couples entered late have no judge of their own if their category is scored as a whole" do
    score_by_category
    heat(1, @teachers[0], @students[0], category: 'Open')
    assign
    late = heat(1, @teachers[1], @students[1])

    schedule

    assert_empty late.scores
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
