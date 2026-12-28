# What heat sheets say, for app/typst/heat-sheets.typ.
module HeatSheetHelper
  # How many heats, for each time they're listed, to make a PDF of at a time.
  HEATS_IN_PART = 4000

  # One for each person with heats, and then for studios if the event wants them.
  def heat_sheets_data
    sheets = @people.filter_map { |person| heat_sheet_person(person) unless @heatlist[person].empty? }

    if @event.print_studio_heats && @person.nil?
      studios = [@studio] if @studio
      studios ||= @people.length == 1 ? [] : Studio.by_name.where.not(name: 'Event Staff')
      sheets += studios.filter_map { |studio| heat_sheet_studio(studio) }
    end

    # Typst needs about 80 KB for each heat on a page, and the print server has 2 GB for everything.
    rows = sheets.sum { |sheet| sheet[:sections].sum { |section| section[:days].sum { |day| day[:rows].length } } }

    { sheets: sheets, times: !!@start, parts: [rows.fdiv(HEATS_IN_PART).ceil, 1].max }
  end

  private

  # Every heat with its place in the order they're danced, by id
  def heat_sheet_order
    @heat_sheet_order ||= @heats.values.flatten.each_with_index.to_h { |heat, index| [heat.id, [index, heat]] }
  end

  def heat_sheet_person(person)
    heats = @heatlist[person].uniq.filter_map { |id| heat_sheet_order[id] }.sort_by(&:first).map(&:last)
    sections = [heat_sheet_section(nil, heats) do |heat|
      { who: heat.partners(person).reject { |partner| partner.id == 0 }.map(&:display_name) }
    end]

    if person.type == 'Professional'
      couples = heat_sheet_all.select do |heat|
        heat.entry.instructor_id == person.id && !(heat.entry.lead_id == 0 && heat.entry.follow_id == 0)
      end
      sections << heat_sheet_section('Couples', couples) { |heat| { who: [heat.entry.follow.join(heat.entry.lead)] } } if couples.any?
    end

    { name: person.name, back: person.back&.to_s, studio: person.studio&.name, kind: 'person', sections: sections }
  end

  def heat_sheet_studio(studio)
    @heat_sheet_studios ||= heat_sheet_all.group_by { |heat| heat.entry.subject.studio_id }
    heats = @heat_sheet_studios[studio.id]
    return unless heats

    section = heat_sheet_section(nil, heats) { |heat| { who: [heat.entry.lead.display_name, heat.entry.follow.display_name] } }
    { name: studio.name, back: nil, studio: nil, kind: 'studio', sections: [section] }
  end

  def heat_sheet_all
    @heat_sheet_all ||= @heats.values.flatten
  end

  # Heats by day, with how many there are of each kind. The block says who dances.
  def heat_sheet_section(title, heats)
    days = heats.chunk_while { |one, other| heat_sheet_day(one) == heat_sheet_day(other) }.map do |list|
      rows = list.map do |heat|
        {
          time: heat_sheet_time(heat),
          number: (heat.number == 0 ? '–' : heat.number.abs.to_s), room: heat_sheet_room(heat),
          dance: heat.dance.name, type: heat.category, level: heat.entry.subject_lvlcat(@track_ages).gsub(' - ', '-').sub('- PRO -', 'Pro'),
          scratched: heat.number < 0, **yield(heat)
        }
      end
      { day: heat_sheet_day_name(list.first), rows: rows }
    end

    counts = heats.select { |heat| heat.number > 0 }.
      group_by { |heat| %w[Open Closed].include?(heat.category) ? 'Freestyle' : heat.category }.
      sort_by { |category, _| %w[Multi Solo Freestyle].index(category) || 0 }

    { title: title, days: days, totals: counts.map { |category, list| pluralize(list.length, category) }.join(', ') }
  end

  def heat_sheet_time(heat)
    @heat_sheet_times ||= Hash.new do |times, number|
      times[number] = @start && localized_time(@start[number], @locale)&.gsub(/ [ap]m$/, '').to_s
    end
    @heat_sheet_times[heat.number.abs]
  end

  def heat_sheet_day(heat)
    @start && @start[heat.number.abs]&.to_date
  end

  # Only said when the event is on more than one.
  def heat_sheet_day_name(heat)
    @heat_sheet_days ||= @start ? @start.values.compact.map(&:to_date).uniq : []
    day = heat_sheet_day(heat)
    localized_date(day.iso8601, @locale) if day && @heat_sheet_days.length > 1
  end

  # Which ballroom, if there's more than one. Solos have the floor to themselves.
  def heat_sheet_room(heat)
    return if heat.category == 'Solo'
    return heat.ballroom if heat.ballroom.present?

    case heat.dance_category&.ballrooms || @ballrooms
    when 2
      heat.lead.type == 'Student' ? 'B' : 'A'
    when 3
      heats = @heats[heat.number.abs].select { |other| other.ballroom.blank? }
      heats.index(heat) >= heats.length / 2 ? 'B' : 'A'
    when 4
      heat.subject.studio.ballroom
    end
  end
end
