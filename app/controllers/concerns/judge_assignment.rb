# Which judge is to look at which couples. Those who include this also include Printable and Retriable.
module JudgeAssignment
  extend ActiveSupport::Concern

  # What it takes to tell which category a heat is in
  HEAT_CATEGORIES = [:solo, :entry, dance: %i[open_category closed_category multi_category solo_category
    pro_open_category pro_closed_category pro_multi_category pro_solo_category].index_with(:extensions)].freeze

  private

  # Judging that has begun is left alone: heats where anyone has a mark or a comment, and for categories that
  # are scored as a whole, the students who have one and those they dance with.
  def delete_judge_assignments_in_unscored_heats
    assigned, marked = Score.includes(:heat).partition do |score|
      !score.value && !score.good && !score.bad && score.comments.blank?
    end

    begun = marked.filter_map { |score| score.heat&.number }.to_set
    students = marked.select(&:category_score?).group_by(&:actual_category_id).
      transform_values { |scores| scores.map(&:person_id) }

    dancing_together = Hash.new do |hash, category_id|
      hash[category_id] = category_assignment_units(category_id).map { |unit| unit[:students] }
    end

    assigned.reject! do |score|
      if score.category_score?
        judged = students[score.actual_category_id]
        judged && (judged.include?(score.person_id) ||
          dancing_together[score.actual_category_id].any? { |group| group.include?(score.person_id) && group.intersect?(judged) })
      else
        score.heat.nil? || begun.include?(score.heat.number)
      end
    end

    Score.where(id: assigned).delete_all
  end

  # Couples in heats that nobody has a score or an assignment in
  def assign_heats_to_judges(judges)
    begun = Score.joins(:heat).pluck(:number).uniq
    share_out judges, Heat.where(number: 0..).where.not(number: begun)
  end

  # Couples who were entered once the others had been given judges
  def assign_unassigned_to_judges
    return unless Event.current.assign_judges?
    return unless Score.where(value: nil, good: nil, bad: nil, comments: nil).any?

    judges = judges_present
    return if judges.empty?

    retry_transaction { share_out judges, Heat.where(number: 0.1..).where.missing(:scores) }
  end

  def judges_present
    Person.includes(:judge).where(type: 'Judge').select(&:present?).shuffle
  end

  # Couples go to a judge in their ballroom who isn't dancing, whoever has fewest in the heat and then in all.
  # If nobody in their ballroom is free it's another, and if nobody is, they have none and the judges' lists show
  # the heat in red.
  def share_out(judges, heats)
    heats = heats.where.not(category: 'Solo').order(:number, :id).includes(HEAT_CATEGORIES).reject(&:category_scored?)
    return if heats.empty?

    rooms = judges.any? { |judge| ballroom_of(judge) } ? ballrooms_by_heat : {}
    total = judges.index_with(0)
    others = Heat.where(number: heats.map(&:number).uniq).includes(:entry, :scores).group_by(&:number)

    heats.group_by(&:number).each do |number, couples|
      dancers = others[number].flat_map { |heat| [heat.entry.lead_id, heat.entry.follow_id] }
      free = judges.reject { |judge| judge.exclude_id && dancers.include?(judge.exclude_id) }
      given = others[number].flat_map(&:scores).map(&:judge_id).tally
      here = judges.index_with { |judge| given[judge.id] || 0 }

      couples.each do |heat|
        room = rooms[heat.id]
        able = room ? free.select { |judge| [nil, room].include? ballroom_of(judge) } : free
        judge = (able.presence || free).min_by { |each| [here[each], total[each]] }
        next unless judge

        here[judge] += 1
        total[judge] += 1
        Score.create! heat: heat, judge: judge
      end
    end
  end

  # The only ballroom a judge is to be in, if there is one
  def ballroom_of(judge)
    ballroom = judge.judge&.ballroom
    ballroom unless ballroom.blank? || ballroom == 'Both'
  end

  # Where each couple dances, as the agenda has it
  def ballrooms_by_heat
    @include_times = true  # Override for admin view
    generate_agenda

    @agenda.values.flatten(1).each_with_object({}) do |(_number, rooms), found|
      rooms.each { |room, heats| heats.each { |heat| found[heat.id] = room&.to_s } }
    end
  end

  # Students who dance with each other have the same judge, and in each category as far as possible another.
  def assign_categories_to_judges(judges)
    history = Hash.new { |hash, student| hash[student] = [] }

    Category.where(use_category_scoring: true).order(:order, :id).each do |category|
      loads = judges.index_with(0)
      kept = Score.where(heat_id: -category.id).pluck(:person_id, :judge_id).to_h

      units = category_assignment_units(category.id).sort_by { |unit| -unit[:heat_count] }
      begun, units = units.partition { |unit| unit[:students].intersect?(kept.keys) }

      begun.each do |unit|
        judge = judges.find { |judge| unit[:students].any? { |student| kept[student] == judge.id } }
        next unless judge

        loads[judge] += unit[:heat_count]

        unit[:students].each do |student|
          history[student] << judge
          Score.create! heat_id: -category.id, judge: judge, person_id: student unless kept[student]
        end
      end

      units.each do |unit|
        judge = judges.min_by do |judge|
          loads[judge] + 1000 * unit[:students].count { |student| history[student].include?(judge) }
        end

        loads[judge] += unit[:heat_count]

        unit[:students].each do |student|
          history[student] << judge
          Score.create! heat_id: -category.id, judge: judge, person_id: student
        end
      end
    end
  end

  # The students in a category, by who dances with whom
  def category_assignment_units(category_id)
    @heats_by_category ||= Heat.where(number: 0..).where.not(category: 'Solo').order(:number, :id).
      includes(HEAT_CATEGORIES, entry: %i[lead follow]).group_by { |heat| heat.dance_category&.base_category&.id }

    partners = Hash.new { |hash, student| hash[student] = Set.new }
    heat_count = Hash.new(0)

    (@heats_by_category[category_id] || []).each do |heat|
      lead, follow = [heat.entry.lead, heat.entry.follow].map { |person| person.id if person.type == 'Student' }

      heat_count[lead] += 1 if lead
      heat_count[follow] += 1 if follow

      if lead && follow
        partners[lead].add(follow)
        partners[follow].add(lead)
      end
    end

    find_connected_components(partners, heat_count.keys).map do |students|
      { students: students, heat_count: students.sum { |student| heat_count[student] } }
    end
  end

  def find_connected_components(partnerships, all_student_ids)
    groups = []
    visited = Set.new

    partnerships.keys.each do |student_id|
      next if visited.include?(student_id)

      group = Set.new
      queue = [student_id]

      while queue.any?
        current = queue.shift
        next if visited.include?(current)

        visited.add(current)
        group.add(current)

        partnerships[current].each do |partner_id|
          queue.push(partner_id) unless visited.include?(partner_id)
        end
      end

      groups << group.to_a if group.any?
    end

    all_student_ids.each do |student_id|
      groups << [student_id] unless visited.include?(student_id)
    end

    groups
  end
end
