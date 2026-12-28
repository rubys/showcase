# What the smaller lists say, for the templates in app/typst.
module ListHelper
  # Main tables first, then each option's. The views' own instance variables are TablesController's.
  def table_list_data
    lists = [["Main Event", nil, @main_tables.map { |table| [table, table.people] }]] +
      @options_with_tables.map { |data| [data[:option].name, data[:option].id, data[:tables].map { |table| [table, table.person_options.map(&:person)] }] }

    { lists: lists.reject { |_, _, tables| tables.empty? }.map { |title, option, tables|
      waiting = @unseated_people[option || :main_event]
      {
        title: title, issues: @table_issues.select { |issue| issue[:option_id] == option }.map { |issue| table_issue_text(issue) },
        waiting: waiting ? seated_studios(waiting[:people].to_a) : [],
        tables: tables.map { |table, people| { number: table.number, position: table_position(table), studios: seated_studios(people) } }
      }
    } }
  end

  def tables_by_studio_data
    { lists: @options_studios_tables.map { |title, studios|
      at = studios.flat_map { |studio, tables| tables.map { |seated| [seated[:table], studio.name] } }
      {
        title: title,
        tables: at.group_by(&:first).sort_by { |table, _| [table.number, table.id] }.map { |table, list| { number: table.number, studios: list.map(&:last).sort } },
        studios: studios.map { |studio, tables| { name: studio.name, tables: tables.map { |seated|
          { number: seated[:table].number, position: table_position(seated[:table]), people: seated_people(seated[:people]) }
        } } }
      }
    } }
  end

  def staff_data
    {
      professionals: @professionals.map { |person| { name: person.name, studio: person.studio&.name, back: person.back } },
      staff: @staff.people.by_name.map { |person| { name: person.name, role: person.type } }, title: @staff.name
    }
  end

  def guest_pass_data
    { people: @people.map { |person| { name: person.display_name, package: person.package&.name } } }
  end

  # Each question's answers, and how many gave each if there's a choice.
  def answers_data
    { options: @answer_data.map { |option, questions| { name: option.name, questions: questions.map { |question, answers|
      given = answers.map { |answer| answer.answer_value.presence }
      choices = question.question_type == 'radio' ? (Array(question.choices) | given.compact) : []
      {
        text: question.question_text, counts: choices.map { |choice| { choice: choice, count: given.count(choice) } },
        answers: answers.map { |answer| { name: answer.person.name, studio: answer.person.studio&.name, answer: answer.answer_value.presence } }
      }
    } } } }
  end

  # What to play for each heat, in the order they're danced.
  def dance_list_data
    heats = Heat.where(number: 1..).order(:number, :id).
      includes({ entry: [:lead, :follow] }, { solo: :combo_dance }, dance: { multi_children: :dance }).group_by(&:number)

    sections = heats.map { |number, list| [list.first.dance_category&.name, dance_list_rows(number, list)] }.
      chunk_while { |one, other| one.first == other.first }
    { sections: sections.map { |list| { title: list.first.first, rows: list.flat_map(&:last) } } }
  end

  private

  def table_issue_text(issue)
    if issue[:type] == :non_contiguous_studio
      "#{issue[:studio]} has tables that aren't together: #{issue[:tables].join(', ')}"
    else
      "#{issue[:studio1]} and #{issue[:studio2]} aren't next to each other (distance: #{issue[:distance]})"
    end
  end

  def table_position(table)
    "Row #{table.row}, column #{table.col}" if table.row && table.col
  end

  def seated_people(people)
    people.sort_by { |person| [person.name, person.id] }.map { |person| { name: person.name, type: person.type } }
  end

  def seated_studios(people)
    people.select(&:studio).group_by(&:studio).sort_by { |studio, _| studio.name }.
      map { |studio, list| { name: studio.name, people: seated_people(list) } }
  end

  def dance_list_rows(number, heats)
    shown = { number: number == number.to_i ? number.to_i.to_s : number.to_s }

    if heats.first.solo
      return heats.map do |heat|
        song = [heat.solo&.song, heat.solo&.artist].select(&:present?).join(' - ')
        shown.merge part: nil, kind: heat.category, play: [heat.dance.name, heat.solo&.combo_dance&.name].compact.join(' / '), of: nil, song: song.presence
      end
    end

    # what's told apart by nobody isn't by the DJ either
    kinds = heats.map(&:category).uniq.sort
    kinds -= %w[Open Closed] if Event.current.heat_range_cat == 1
    shown.merge! kind: kinds.join('/').presence, song: nil

    dances = heats.map(&:dance).uniq
    length = dances.filter_map(&:heat_length).max
    names = dances.map(&:name).uniq.join(' / ')
    return [shown.merge(part: nil, play: names, of: nil)] unless length && kinds.include?('Multi')

    # eight couples or fewer go straight to the final
    semis = heats.group_by(&:dance).any? { |dance, list| dance.semi_finals && list.map(&:entry_id).uniq.size > 8 }
    rounds = semis ? [['Semi-final', 0], ['Final', length]] : [['Dance', 0]]
    firsts = heats.uniq(&:dance)
    rounds.flat_map do |round, before|
      (1..length).map do |slot|
        play = firsts.filter_map { |heat| heat.dance.heat_length ? heat_multi_dance_names(heat, before + slot) : heat.dance.name }.uniq
        shown.merge part: "#{round} #{slot}", play: play.join(' / ').presence || "DJ's choice", of: names
      end
    end
  end
end
