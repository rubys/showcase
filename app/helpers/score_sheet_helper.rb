# What students' score sheets say, for app/typst/scores.typ.
module ScoreSheetHelper
  # One for each person who danced, once there's a score for anybody.
  def score_sheets_data
    sheets = Score.where.not(value: [nil, '']).or(Score.where.not(good: [nil, ''])).or(Score.where.not(bad: [nil, ''])).
      or(Score.where.not(comments: [nil, ''])).exists? ? @people.reject { |person| person.id == 0 }.filter_map { |person| score_sheet(person) } : []

    { sheets: sheets }
  end

  private

  def score_sheet(person)
    heats = score_sheet_heats[person.id] || []
    categories = score_sheet_categories(person, heats)
    listed = heats.reject { |heat| @event.student_judge_assignments && heat.dance_category&.use_category_scoring }.
      select { |heat| heat.number > 0 || heat.scores.any? { |score| score_sheet_given?(score) } }
    return if listed.empty? && categories.empty?

    { name: person.name, studio: person.studio&.name, heats: listed.map { |heat| score_sheet_heat(heat, person) },
      categories: categories, rankings: score_sheet_rankings(person, heats) }
  end

  # By who's in them, in the order they're danced.
  def score_sheet_heats
    @score_sheet_heats ||= @heats.sort_by { |heat| [heat.number.abs, heat.id] }.each_with_object({}) do |heat, list|
      score_sheet_dancers(heat).each { |person| (list[person.id] ||= []) << heat }
    end
  end

  def score_sheet_dancers(heat)
    floor = heat.solo ? heat.solo.formations.select(&:on_floor).map(&:person) : []
    [heat.lead, heat.follow, *floor].uniq.reject { |person| person.id == 0 }
  end

  def score_sheet_given?(score)
    [score.value, score.good, score.bad, score.comments].any?(&:present?)
  end

  # How many slots come before the final's. As in Dance#scrutineering, eight couples or fewer don't have both.
  def score_sheet_semis
    @score_sheet_semis ||= @heats.group_by(&:dance).to_h do |dance, heats|
      [dance, dance.semi_finals && heats.map(&:entry_id).uniq.size > 8 ? dance.heat_length.to_i : 0]
    end
  end

  def score_sheet_skills
    @score_sheet_skills ||= Feedback.items(@event.feedback_style)
  end

  # Each judge's feedback has a line of its own. Without any, all their scores are on one.
  def score_sheet_heat(heat, person)
    scores = heat.scores.select { |score| score_sheet_given?(score) }
    # those who were in the final have their marks from that, and not who called them back
    semis = score_sheet_semis[heat.dance]
    scores.reject! { |score| score.slot.to_i <= semis } if semis > 0 && scores.any? { |score| score.slot.to_i > semis }
    scores = scores.sort_by { |score| [score.judge.name, score.judge_id, score.slot || 0, score.id] }
    judges = scores.chunk_while { |one, other| one.judge_id == other.judge_id }.map do |list|
      marks = @event.scoring_for(heat.category) == '+' ? [] : list.map { |score| score_sheet_mark(score) }
      { score: marks.reject(&:blank?).join(' '), good: score_sheet_named(list.map(&:good)), bad: score_sheet_named(list.map(&:bad)) }
    end
    given = judges.select { |judge| judge[:good].any? || judge[:bad].any? }
    lines = given.any? ? judges.select { |judge| judge.values.any?(&:present?) } : [{ score: judges.map { |judge| judge[:score] }.reject(&:empty?).join(' · '), good: [], bad: [] }]

    others = (score_sheet_dancers(heat) - [person])
    others.sort_by!(&:name) if others.length > 1
    {
      number: heat.number == 0 ? '–' : heat.number.abs.to_s, dance: heat.dance.name, type: heat.category, who: others.map(&:display_name),
      level: heat.entry.subject_lvlcat(@track_ages).gsub(' - ', '-').sub('- PRO -', 'Pro'),
      lines: lines, notes: scores.flat_map { |score| [score_sheet_parts(score), score.comments&.strip.presence].compact }
    }
  end

  # A score that's given in parts is their total. A part that's still at zero wasn't given.
  def score_sheet_mark(score)
    value = score.value.to_s.strip
    if value.start_with? '{'
      parts = score_sheet_given_parts(score).values
      parts.any? && parts.all? { |part| part.match?(/\A\d+\z/) } ? parts.sum(&:to_i).to_s : ''
    else
      value == 'F' ? @event.finalist : value
    end
  end

  def score_sheet_given_parts(score)
    return {} unless score.value.to_s.strip.start_with? '{'
    JSON.parse(score.value).transform_values { |part| part.to_s.strip }.reject { |_, part| part.empty? || part == '0' }
  end

  def score_sheet_parts(score)
    score_sheet_given_parts(score).map { |name, part| "#{name.humanize}: #{part}" }.join(', ').presence
  end

  def score_sheet_named(lists)
    names = score_sheet_skills.to_h
    lists.flat_map { |list| list.to_s.split }.uniq.map { |abbr| names[abbr] || abbr }
  end

  # When a category is scored as a whole: what each judge says of each skill.
  def score_sheet_categories(person, heats)
    @score_sheet_by_person ||= @category_scores.group_by { |(id, _), _| id }
    given = (@score_sheet_by_person[person.id] || []).flat_map do |(_, category), scores|
      scores.values.map { |score| [@categories[category], score] }
    end

    given.select(&:first).sort_by { |category, score| [category.order || 0, category.id, score.judge.name, score.id] }.map do |category, score|
      good, bad = score.good.to_s.split, score.bad.to_s.split
      dances = heats.select { |heat| heat.number >= 1 && heat.dance_category&.base_category == category }.map { |heat| heat.dance.name }.uniq
      {
        name: category.name, judge: score.judge.display_name, dances: dances, overall: score_sheet_mark(score).presence,
        excellent: score_sheet_skills.filter_map { |abbr, name| name if good.include?(abbr) && !bad.include?(abbr) },
        good: score_sheet_skills.filter_map { |abbr, name| name unless good.include?(abbr) || bad.include?(abbr) },
        needs: score_sheet_skills.filter_map { |abbr, name| name if bad.include?(abbr) },
        comments: score.comments&.strip.presence
      }
    end
  end

  # How they did in competitions with a final.
  def score_sheet_rankings(person, heats)
    @score_sheet_finals ||= Hash.new { |finals, dance| finals[dance] = dance.scrutineering }

    heats.select { |heat| heat.dance.semi_finals && [heat.entry.lead_id, heat.entry.follow_id].include?(person.id) }.filter_map do |heat|
      summary, ranks = @score_sheet_finals[heat.dance]
      next unless ranks[heat.entry_id]
      { number: heat.number.abs.to_s, dance: heat.dance.name, who: (score_sheet_dancers(heat) - [person]).map(&:display_name),
        results: (summary[heat.entry_id] || {}).map { |name, rank| "#{name}: #{rank.to_i == rank ? rank.to_i : rank}" }, rank: ranks[heat.entry_id].to_s }
    end
  end
end
