# What the master, judge and emcee heat books say, for app/typst/heat-book.typ.
module HeatBookHelper
  def heat_book_data
    {
      kind: %w[judge emcee].include?(@type) ? @type : 'master',
      judge: @judge&.display_name,
      theme: (@event.theme || @event.location).to_s.lines.map(&:strip).reject(&:empty?),
      comments: !!@event.judge_comments, solo_scoring: @event.solo_scoring,
      agenda: heat_book_agenda,
      categories: @agenda.filter_map { |name, heats| heat_book_category(name, heats) unless heats.empty? }
    }
  end

  private

  def heat_book_agenda
    @agenda.map do |name, heats|
      scheduled = name != 'Unscheduled'
      timed = scheduled && @start && @cat_start[name]
      day = if @oneday then nil
        elsif timed then Date::DAYNAMES[@cat_start[name].wday]
        else @categories[name]&.day.presence
      end

      {
        id: name, name: heat_book_name(name), day: day,
        first: (heats.first&.first.to_s if scheduled), last: (heats.last&.first.to_s if scheduled),
        start: (localized_time(@cat_start[name], @locale) if timed),
        finish: (localized_time(@cat_finish[name], @locale) if timed)
      }
    end
  end

  def heat_book_name(name)
    @agenda_display_names&.dig(name) || name
  end

  def heat_book_category(name, cat_heats)
    # competitions of several dances are in the agenda once for each
    heats = cat_heats.chunk_while { |one, other| one.first == other.first }.filter_map do |same|
      number, ballrooms = same.first
      heat_book_heat(name, number, ballrooms, same.flat_map { |_, rooms| rooms.values.flatten })
    end

    { id: name, name: heat_book_name(name), heats: heats } if heats.any?
  end

  def heat_book_heat(category, number, ballrooms, everyone)
    ballrooms = ballrooms.transform_values { |heats| heat_book_assigned(heats) }.reject { |_, heats| heats.empty? }
    heats = ballrooms.values.flatten
    first = heats.first
    return unless first

    if @type == 'judge' && first.category == 'Solo'
      return if @show_solos == 'none'
      return if @show_solos == 'even' && number.to_i.odd?
      return if @show_solos == 'odd' && number.to_i.even?
      return { number: number.to_s, solo: heat_book_solo(first) }
    end

    # who was in the heat before is of use to an emcee
    @heat_book_before, @heat_book_now = @heat_book_now, Set.new if number > 0

    {
      number: number.to_s, title: (heat_book_title(category, first, everyone) if number > 0),
      time: (localized_time(@start[number], @locale) if @start && number > 0),
      count: pluralize(heats.length, 'entry'), scratched: heats.all? { |heat| heat.number < 0 },
      scoring: (@event.scoring_for(first.category) if @type == 'judge'),
      rooms: ballrooms.map { |room, list| { room: room&.to_s, groups: heat_book_groups(list, number) } }
    }
  end

  # A judge's own book has only the couples they're to score.
  def heat_book_assigned(heats)
    return heats unless @judge && %w[Open Closed].include?(heats.first&.category)
    heats.select { |heat| @assignments[heat.id] == @judge.display_name }
  end

  def heat_book_title(category, heat, everyone)
    dance = heat.dance
    title = []
    title << heat.category unless @combine_open_and_closed && %w[Open Closed].include?(heat.category) &&
      dance.open_category_id == dance.closed_category_id

    one, other = everyone.first, everyone.last
    if one.dance_id == other.dance_id && one.child_dance_name == other.child_dance_name && one.dance.multi_levels.empty?
      title << heat.display_dance_name
      title << "/ #{heat.solo.combo_dance.name}" if heat.category == 'Solo' && heat.solo&.combo_dance && !heat.child_dance_name
    else
      title << heat_book_name(category)
    end
    title.join(' ')
  end

  # Those in one ballroom. When competitions are danced together, by competition.
  def heat_book_groups(heats, number)
    same = heats.first.dance_id == heats.last.dance_id && heats.first.dance.multi_levels.empty?
    heats.chunk_while { |one, other| one.dance_id == other.dance_id }.with_index.map do |list, index|
      dance = list.first.dance
      name = dance.multi_levels.first&.name || list.first.display_dance_name unless same && index == 0
      { name: name, rows: list.map { |heat| heat_book_row(heat, number) } }
    end
  end

  def heat_book_row(heat, number)
    one, two = heat.lead, heat.follow
    one, two = two, one unless @column_order == 1 || one.type == 'Student'
    floor = heat.solo ? heat.solo.formations.each_with_index.select { |formation, _| formation.on_floor } : []
    ones, twos = floor.partition { |_, index| index.even? }.map { |list| list.map { |formation, _| formation.person } }

    {
      dance: (heat_book_dance(heat) if number == 0),
      back: heat.category == 'Solo' ? nil : heat.back&.to_s,
      one: heat_book_people([one, *ones]), two: heat_book_people([two, *twos]),
      level: %w[judge emcee].include?(@type) ? heat.entry.subject_lvlcat(@track_ages).gsub(' - ', '-').sub('- PRO -', 'Pro') : heat.entry.level_name,
      studio: heat.studio.name, scratched: heat.number < 0,
      judge: (@assignments[heat.id].to_s.gsub(/[^A-Z]/, '') if @type == 'judge' && !@judge)
    }
  end

  def heat_book_dance(heat)
    combo = " / #{heat.solo.combo_dance.name}" if heat.category == 'Solo' && heat.solo&.combo_dance && !heat.child_dance_name
    "#{heat.category} #{heat.display_dance_name}#{combo}"
  end

  def heat_book_people(people)
    people.reject { |person| person.id == 0 }.map do |person|
      @heat_book_now&.add person.id
      { name: person.display_name, again: @type == 'emcee' && !!@heat_book_before&.include?(person.id) }
    end
  end

  # What's at the top of the form for scoring a solo.
  def heat_book_solo(heat)
    entry, solo = heat.entry, heat.solo
    dancers = @column_order == 1 || heat.follow.type == 'Professional' ? [heat.lead, heat.follow] : [heat.follow, heat.lead]
    studio = dancers.first.studio.name
    dancers += solo.formations.select(&:on_floor).map(&:person)
    names = dancers.length == 2 ? dancers.first.join(dancers.last) : dancers.map(&:display_name).to_sentence

    {
      dance: [heat.dance.name, solo.combo_dance&.name].compact.join(' / '), level: entry.level_name,
      studio: studio, names: names,
      # for the form with a score for each of four parts
      student: entry.instructor_id ? entry.lead.join(entry.follow) : heat.subject.display_name,
      student_studio: heat.subject.studio&.name,
      teacher: (entry.instructor_id ? entry.instructor : entry.partner(heat.subject))&.display_name
    }
  end
end
