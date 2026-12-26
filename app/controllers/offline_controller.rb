# Lets a judge's browser score without a network: it downloads the tables judging reads, draws the
# judge's pages itself, and later sends back what the judge changed.
#
# These two routes are the server's half of Red Ballroom's local-first design
# (https://github.com/rubys/red-ballroom, branch local-first), which compares them against its own.
class OfflineController < ApplicationController
  # Changes arrive after the browser was offline, when its form token may be stale; the route is
  # still behind the judges' authentication, and the judge is part of the URL.
  skip_before_action :verify_authenticity_token, only: [:changes]

  # The tables the judges' pages read, each with the columns they read. Nothing else leaves the
  # server: no payments, packages, questions, answers or seating, and none of these tables' other
  # columns, such as contact details, prices, invoices and seating. A column added to the schema
  # stays here until it's named in this list. The blobs' byte_size, filename and service_name
  # aren't read, but can't be NULL.
  COLUMNS = {
    active_storage_attachments: %w[
      id blob_id created_at name record_id record_type
    ],
    active_storage_blobs: %w[
      id byte_size content_type created_at filename key service_name
    ],
    ages: %w[
      id category created_at updated_at
    ],
    cat_extensions: %w[
      id category_id created_at day duration order part start_heat time updated_at
    ],
    categories: %w[
      id ballrooms created_at day duration max_heat_size name order pro split time updated_at
      use_category_scoring
    ],
    dances: %w[
      id closed_category_id col created_at heat_length multi_category_id name open_category_id
      order pro_closed_category_id pro_multi_category_id pro_open_category_id pro_solo_category_id
      row semi_finals solo_category_id updated_at
    ],
    entries: %w[
      id age_id created_at follow_id instructor_id lead_id level_id studio_id updated_at
    ],
    events: %w[
      id assign_judges backnums ballrooms closed_scoring column_order counter_color created_at
      current_heat date heat_length heat_range_cat judge_comments location max_heat_size
      multi_scoring name open_scoring pro_am solo_length solo_scoring student_judge_assignments
      track_ages updated_at
    ],
    feedbacks: %w[
      id abbr created_at order updated_at value
    ],
    formations: %w[
      id created_at on_floor person_id solo_id updated_at
    ],
    heats: %w[
      id ballroom category created_at dance_id entry_id number updated_at
    ],
    judges: %w[
      id ballroom created_at person_id present review_solos show_assignments sort updated_at
    ],
    levels: %w[
      id created_at name updated_at
    ],
    multi_levels: %w[
      id created_at dance_id name updated_at
    ],
    multis: %w[
      id created_at dance_id parent_id slot updated_at
    ],
    people: %w[
      id age_id back created_at level_id name studio_id type updated_at
    ],
    scores: %w[
      id bad comments created_at good heat_id judge_id person_id slot updated_at value
    ],
    solos: %w[
      id artist category_override_id combo_dance_id created_at heat_id order song updated_at
    ],
    songs: %w[
      id artist created_at dance_id order title updated_at
    ],
    studios: %w[
      id ballroom created_at name tables updated_at
    ],
  }.transform_keys(&:to_s).freeze

  TABLES = COLUMNS.keys.freeze

  # GET /offline/:judge/data: the schema and rows of TABLES, ids included, in the order SQLite keeps
  # them, with only the columns COLUMNS names, and their sqlite_sequence counters, so a copy loaded
  # from this numbers new rows as this server would.
  def data
    db = ActiveRecord::Base.connection
    ddl = db.select_rows(<<~SQL)
      SELECT type, tbl_name, sql FROM sqlite_master
      WHERE sql IS NOT NULL AND type IN ('table', 'index')
      ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END, rowid
    SQL

    tables = ddl.select { |kind, table, _| kind == 'table' && TABLES.include?(table) }.map do |_, table, sql|
      result = db.select_all(%(SELECT * FROM "#{table}" ORDER BY rowid))
      keep = result.columns.each_index.select { |i| COLUMNS[table].include?(result.columns[i]) }
      {
        name: table,
        schema: sql,
        columns: result.columns.values_at(*keep),
        rows: result.rows.map { |row| row.values_at(*keep).map { |value| column_value(value) } }
      }
    end

    indexes = ddl.select { |kind, table, _| kind == 'index' && TABLES.include?(table) }.map(&:last)

    sequence = []
    if db.select_value("SELECT count(*) FROM sqlite_master WHERE name = 'sqlite_sequence'").to_i > 0
      sequence = db.select_rows('SELECT name, seq FROM sqlite_sequence ORDER BY name')
        .select { |name, _| TABLES.include?(name) }
    end

    response.headers['Cache-Control'] = 'no-store'
    render json: { tables: tables, indexes: indexes, sequence: sequence }
  end

  # POST /offline/:judge/changes: what a judge changed in their own browser. A score that came from
  # this server is named by its id; a new one by judge, heat, slot and student, matching the first
  # such score, and keeps the id it had in the browser if no score here has had it yet. Cleared
  # scores are deleted before the others are applied. Values are set, never toggled, so the same
  # changes can be sent twice; scores not named are left alone.
  # Answers how many scores changed and which had been changed here meanwhile: changed to something
  # other than the judge's values, cleared after a change, or deleted. The judge's values are kept.
  # Changes for no judge, or not as the browser writes them, are refused whole with 422 and the
  # reason (see changes_problem).
  def changes
    judge = Integer(request.path_parameters[:judge], 10) rescue 0
    body = JSON.parse(request.raw_post) rescue nil
    problem = judge > 0 && Person.exists?(judge) ? changes_problem(body) : "there's no judge #{judge}"
    if problem
      response.headers['Cache-Control'] = 'no-store'
      return render json: { error: problem }, status: :unprocessable_entity
    end

    count = 0
    conflicts = []

    Score.transaction do
      # Cleared scores go first: a judge who clears a score and gives the heat a new one sends
      # both, and the new one, found by its heat, slot and student, would otherwise land on the
      # one cleared, which is then deleted.
      Array(body['cleared']).each do |change|
        score = Score.find_by(id: change['id'], judge_id: judge)
        next unless score
        base = change['base_updated_at']
        conflicts << { id: score.id, reason: 'changed' } if base && base != score.updated_at_before_type_cast
        score.destroy!
        count += 1
      end

      Array(body['scores']).each do |change|
        values = change.slice(*%w[heat_id slot person_id value good bad comments])
        base = change['base_updated_at']

        score = nil
        stale = false
        if (id = change['id'])
          score = Score.find_by(id: id, judge_id: judge)
          if score.nil?
            conflicts << { id: id, reason: 'deleted' }
          else
            stale = base && base != score.updated_at_before_type_cast
          end
        end

        score ||= Score.where(judge_id: judge, heat_id: values['heat_id'], slot: values['slot'],
          person_id: values['person_id']).order(:id).first

        if score
          score.assign_attributes(values)
          if score.changed?
            # Someone else changed it since the judge's copy, to something else.
            conflicts << { id: score.id, reason: 'changed' } if stale
            score.save!
            count += 1
          end
        else
          score = Score.new(values.merge('judge_id' => judge))
          local = change['local_id']
          seq = Score.connection.select_value("SELECT seq FROM sqlite_sequence WHERE name = 'scores'").to_i
          score.id = local if local && local > seq
          score.save!
          count += 1
        end
      end

      if (settings = body['settings']).is_a?(Hash)
        row = Judge.where(person_id: judge).order(:id).first || Judge.new(person_id: judge)
        row.sort = settings['sort']
        row.show_assignments = settings['show_assignments'] || 'first'
        row.save! if row.changed?
      end
    end

    response.headers['Cache-Control'] = 'no-store'
    render json: { changed: count, conflicts: conflicts }
  end

  private

  SCORE_KEYS = { 'heat_id' => Integer, 'slot' => Integer, 'person_id' => Integer, 'value' => String,
    'good' => String, 'bad' => String, 'comments' => String }.freeze

  # Why body isn't changes as the browser writes them, or nil. Every score names all of SCORE_KEYS,
  # each an integer or a string as its column is, or null; a category score (heat_id below 0) names
  # its student. Red Ballroom makes the same checks, word for word, so the two can be compared.
  def changes_problem(body)
    return "the body isn't a JSON object" unless body.is_a?(Hash)

    scores = body['scores']
    return "scores isn't a list" unless scores.nil? || scores.is_a?(Array)
    Array(scores).each_with_index do |change, i|
      at = "scores[#{i}]"
      return "#{at} isn't an object" unless change.is_a?(Hash)
      { 'id' => Integer, 'local_id' => Integer, 'base_updated_at' => String }.each do |key, kind|
        problem = kind_problem(change, key, kind, false, "#{at}.#{key}")
        return problem if problem
      end
      SCORE_KEYS.each do |key, kind|
        problem = kind_problem(change, key, kind, true, "#{at}.#{key}")
        return problem if problem
      end
      heat = change['heat_id']
      return "#{at}.person_id is needed for a category score" if heat && heat < 0 && change['person_id'].nil?
    end

    cleared = body['cleared']
    return "cleared isn't a list" unless cleared.nil? || cleared.is_a?(Array)
    Array(cleared).each_with_index do |change, i|
      at = "cleared[#{i}]"
      return "#{at} isn't an object" unless change.is_a?(Hash)
      return "#{at}.id isn't an integer" unless int64?(change['id'])
      problem = kind_problem(change, 'base_updated_at', String, false, "#{at}.base_updated_at")
      return problem if problem
    end

    settings = body['settings']
    unless settings.nil?
      return "settings isn't an object" unless settings.is_a?(Hash)
      %w[sort show_assignments].each do |key|
        problem = kind_problem(settings, key, String, true, "settings.#{key}")
        return problem if problem
      end
    end

    nil
  end

  # Why hash[key], at `at`, isn't a kind (Integer or String) or null, or nil.
  def kind_problem(hash, key, kind, required, at)
    return (required ? "#{at} is missing" : nil) unless hash.key?(key)
    value = hash[key]
    return nil if value.nil?
    return "#{at} isn't an integer or null" if kind == Integer && !int64?(value)
    return "#{at} isn't a string or null" if kind == String && !value.is_a?(String)
    nil
  end

  def int64?(value)
    value.is_a?(Integer) && value >= -2**63 && value < 2**63
  end

  # A column's value as JSON: a blob is { hex: ... }.
  def column_value(value)
    if value.is_a?(String) && value.encoding == Encoding::BINARY
      { hex: value.unpack1('H*') }
    else
      value
    end
  end
end
