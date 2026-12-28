class ScoresController < ApplicationController
  include Printable
  include Retriable
  before_action :set_score, only: %i[ show edit update destroy ]

  # Skip CSRF for batch upload - offline sync scenario means CSRF token may be stale
  # Security: Still protected by HTTP Basic Auth, judge-specific URL prevents cross-judge attacks
  skip_before_action :verify_authenticity_token, only: [:batch_scores]

  include ActiveStorage::SetCurrent

  SCORES = {
    "Open" => %w(1 2 3 F),
    "Closed" => %w(B S G GH).reverse,
    "Solo" => %w(B S G GH).reverse,
    "Multi" => %w(1 2 3 F)
  }

  WEIGHTS = [5, 3, 2, 1]

  # GET /scores/callbacks
  def callbacks
    setup_score_view_params
    
    # Get scrutineering dances only
    dances = Dance.where(semi_finals: true).includes(:heats).ordered
    @scores = {}

    # Heats that have been scored, by dance
    @scored_heats = Heat.joins(:scores).where(dance: dances, number: 1..).distinct.
      pluck(:dance_id, :number).group_by(&:first).transform_values {|heats| heats.map(&:last)}

    dances.each do |dance|
      process_dance_for_callbacks(dance, dances)
    end
    
    handle_post_request('callbacks')
  end

  # GET /scores or /scores.json
  def heatlist
    setup_heatlist_data
    render :heatlist, status: (@browser_warn ? :upgrade_required : :ok)
  end

  # GET /scores/:judge/heats - ERB-to-JS SPA for offline support
  def spa
    @judge = Person.find(params[:judge].to_i)
    @heat_number = params[:heat]  # nil if not provided - shows heatlist; keep as string for fractional heats
    @style = params[:style] || 'radio'

    # Pre-render heatlist so user sees content immediately (JS will re-render when ready)
    setup_heatlist_data unless @heat_number

    render layout: false
  end

  # GET /scores/:judge/heatlist/qrcode - Returns QR code SVG for the heatlist URL
  # Cacheable forever since the URL contains all inputs (judge ID and style)
  def heatlist_qrcode
    judge = Person.find(params[:judge].to_i)
    style = params[:style] || 'radio'

    # Generate QR code for the heatlist URL
    url = judge_heatlist_url(judge, style: style)
    svg = RQRCode::QRCode.new(url).as_svg(viewbox: true)

    # Cache forever - same URL always produces same QR code
    response.headers['Cache-Control'] = 'public, max-age=31536000, immutable'

    render inline: svg, content_type: 'image/svg+xml'
  end

  # GET /scores/:judge/heats/data - Returns normalized data for offline support (all entities in separate tables)
  #
  # ARCHITECTURAL PRINCIPLE: Server computes, hydration joins, template filters
  #
  # - Server (this action): Compute all derived/display values (e.g., dance_string = "Closed Milonga")
  #   and serialize them in the JSON response. Perform business logic, aggregations, and formatting here.
  #
  # - Hydration (heat_hydrator.js): Join normalized data by resolving IDs to full objects.
  #   Convert { dance_id: 5 } to { dance: { id: 5, name: "Milonga" } }.
  #   Do NOT compute business logic or derived values here.
  #
  # - Templates (ERB/JS): Filter and format data for display (e.g., truncate, titleize, pluralize).
  #   Present data that has already been computed and joined.
  #
  # This separation ensures consistent behavior between ERB and JS views, with a single source of truth
  # for business logic (the server) and clear responsibilities for each layer.
  #
  def heats_data
    event = Event.current
    judge = Person.find(params[:judge].to_i)

    # Load all heats with comprehensive eager loading to prevent N+1 queries
    # This loads: dance with all category associations, entry with people/studios/age/level,
    # solo with formations and people, and scores
    all_heats = Heat.where(number: 1..).includes(
      dance: [
        :open_category, :closed_category, :solo_category, :multi_category,
        :pro_open_category, :pro_solo_category, :pro_multi_category,
        :multi_children, { multi_dances: :parent }
      ],
      entry: [:age, :level, { lead: :studio, follow: :studio, instructor: :studio }],
      solo: [{ formations: { person: :studio } }, :category_override, :combo_dance],
      scores: []
    ).order(:number).to_a

    # Apply sorting logic per heat number to match ERB behavior
    # Group heats by number, sort within each group, then flatten
    sorted_heats = all_heats.group_by(&:number).flat_map do |heat_number, heats_for_number|
      # Get judge's preferences for sorting
      sort_order = judge.sort_order || 'back'
      show = judge.show_assignments || 'first'
      show = 'mixed' unless event.assign_judges > 0 && show != 'mixed' && Person.where(type: 'Judge').count > 1

      # Apply same sorting logic as heat action
      _ballrooms_count, ballrooms = sort_and_group_subjects(heats_for_number, judge, event, heat_number, sort_order, show, false)

      # Flatten ballrooms back to array in sorted order
      ballrooms.values.flatten
    end

    all_heats = sorted_heats

    # Collect all unique entities
    people_set = {}
    studios_set = {}
    entries_set = {}
    dances_set = {}
    ages_set = {}
    levels_set = {}
    categories_set = {}
    solos_set = {}
    formations_set = {}
    scores_set = {}

    # Process all heats and extract entities
    all_heats.each do |heat|
      # Collect dance
      if heat.dance
        dances_set[heat.dance.id] = heat.dance
      end

      # Collect entry and related people
      if heat.entry
        entry = heat.entry
        entries_set[entry.id] = entry

        # Collect lead
        if entry.lead
          people_set[entry.lead.id] = entry.lead
          studios_set[entry.lead.studio_id] = entry.lead.studio if entry.lead.studio
        end

        # Collect follow
        if entry.follow
          people_set[entry.follow.id] = entry.follow
          studios_set[entry.follow.studio_id] = entry.follow.studio if entry.follow.studio
        end

        # Collect instructor
        if entry.instructor
          people_set[entry.instructor.id] = entry.instructor
          studios_set[entry.instructor.studio_id] = entry.instructor.studio if entry.instructor.studio
        end

        # Collect age and level
        ages_set[entry.age.id] = entry.age if entry.age
        levels_set[entry.level.id] = entry.level if entry.level
      end

      # Collect solo and formations
      if heat.solo
        solo = heat.solo
        solos_set[solo.id] = solo

        # Collect combo_dance if present (needed for hydration)
        if solo.combo_dance
          dances_set[solo.combo_dance.id] = solo.combo_dance
        end

        # Load formations for this solo
        solo.formations.each do |formation|
          formations_set[formation.id] = formation
          if formation.person
            people_set[formation.person.id] = formation.person
            studios_set[formation.person.studio_id] = formation.person.studio if formation.person.studio
          end
        end
      end

      # Collect scores (per-heat scores)
      heat.scores.each do |score|
        scores_set[score.id] = score
      end
    end

    # Also collect category scores for this judge (scores with negative heat_id)
    # These are stored with heat_id = -category_id and person_id = student_id
    category_scores = Score.where(judge_id: judge.id).where('heat_id < 0')
    category_scores.each do |score|
      scores_set[score.id] = score
    end

    # Serialize ALL heats with display names
    # NOTE: Do NOT group by number here - individual heat rendering needs all heats
    # The heat list template will handle grouping if needed
    combine_open_and_closed = event.heat_range_cat == 1

    heats_data = all_heats.map do |heat|
      # Compute dance string (matching logic from heat action lines 600-621)
      # Group heats by number to check if all have same dance_id
      heats_same_number = all_heats.select { |h| h.number == heat.number }
      dance_string = if heats_same_number.first.dance_id == heats_same_number.last.dance_id
        "#{heat.category} #{heat.dance.name}"
      else
        "#{heat.category} #{Heat.shared_name(heats_same_number)}"
      end

      # Remove category prefix if combining open and closed
      if combine_open_and_closed && %w(Open Closed).include?(heat.category)
        dance_string = dance_string.sub(/^\w+ /, '')
      end

      # Determine category_id for category scoring (avoids duplicating logic in hydrator)
      category_scoring_category_id = case heat.category
        when 'Closed' then heat.dance.closed_category_id
        when 'Open' then heat.dance.open_category_id || heat.dance.pro_open_category_id
        when 'Solo' then heat.dance.solo_category_id || heat.dance.pro_solo_category_id
        when 'Multi' then heat.dance.multi_category_id || heat.dance.pro_multi_category_id
        end

      # Determine scoring type (avoids duplicating logic in hydrator)
      scoring_type = event.scoring_for(heat.category)

      {
        id: heat.id,
        number: heat.number,
        dance_id: heat.dance_id,
        entry_id: heat.entry_id,
        solo_id: heat.solo&.id,
        category: heat.category,
        ballroom: heat.ballroom,
        dance_string: dance_string,  # Computed dance display string
        category_scoring_category_id: category_scoring_category_id,  # For category scoring lookup
        scoring_type: scoring_type  # Pre-computed scoring type
        # Note: dance and solo objects removed - use dance_id/solo_id with lookups
      }
    end

    # Serialize people (with computed fields)
    people_data = people_set.transform_values do |person|
      {
        id: person.id,
        name: person.name,
        display_name: person.display_name,
        back: person.back,
        type: person.type,
        studio_id: person.studio_id
      }
    end

    # Serialize studios
    studios_data = studios_set.transform_values do |studio|
      {
        id: studio.id,
        name: studio.name
      }
    end

    # Serialize entries
    entries_data = entries_set.transform_values do |entry|
      {
        id: entry.id,
        lead_id: entry.lead_id,
        follow_id: entry.follow_id,
        instructor_id: entry.instructor_id,
        studio_id: entry.studio_id,
        age_id: entry.age_id,
        level_id: entry.level_id,
        pro: entry.pro,
        level_name: entry.level_name,  # Computed field for JavaScript templates
        subject_lvlcat: entry.subject_lvlcat(event.track_ages),
        subject_category: entry.subject_category(event.track_ages)
      }
    end

    # Serialize dances
    dances_data = dances_set.transform_values do |dance|
      {
        id: dance.id,
        name: dance.name,
        order: dance.order,
        heat_length: dance.heat_length,
        semi_finals: dance.semi_finals,
        uses_scrutineering: dance.uses_scrutineering?,
        closed_category_id: dance.closed_category_id,
        open_category_id: dance.open_category_id,
        solo_category_id: dance.solo_category_id,
        multi_category_id: dance.multi_category_id,
        pro_open_category_id: dance.pro_open_category_id,
        pro_solo_category_id: dance.pro_solo_category_id,
        pro_multi_category_id: dance.pro_multi_category_id
      }
    end

    # Serialize ages
    ages_data = ages_set.transform_values do |age|
      {
        id: age.id,
        category: age.category
      }
    end

    # Serialize levels
    levels_data = levels_set.transform_values do |level|
      {
        id: level.id,
        name: level.name,
        initials: level.initials
      }
    end

    # Serialize solos
    solos_data = solos_set.transform_values do |solo|
      {
        id: solo.id,
        combo_dance_id: solo.combo_dance_id
      }
    end

    # Serialize formations
    formations_data = formations_set.transform_values do |formation|
      {
        id: formation.id,
        solo_id: formation.solo_id,
        person_id: formation.person_id,
        on_floor: formation.on_floor
      }
    end

    # Serialize scores
    scores_data = scores_set.transform_values do |score|
      {
        id: score.id,
        heat_id: score.heat_id,
        judge_id: score.judge_id,
        person_id: score.person_id,  # Used for category scores
        value: score.value,
        good: score.good,
        bad: score.bad
      }
    end

    # Compute heat list specific data (from heatlist action)
    assign_judges = event.assign_judges? && params[:style] != 'emcee' && Person.where(type: 'Judge').count > 1

    # Build agenda hash for category headers - show category at first occurrence
    agenda = {}
    last_category = nil
    combine_open_and_closed = event.heat_range_cat == 1

    all_heats.each do |heat|
      # Use same category logic as heatlist.html.erb
      category = if combine_open_and_closed
        heat.dance.open_category || heat.dance.closed_category || heat.dance.solo_category
      else
        case heat.category
        when 'Open' then heat.dance.open_category
        when 'Closed' then heat.dance.closed_category
        when 'Solo' then heat.dance.solo_category
        when 'Multi' then heat.dance.multi_category
        end
      end

      if category != last_category
        cat_name = category&.name || 'Uncategorized'
        agenda[heat.number] = cat_name
        last_category = category
      end
    end

    # Compute scored heats (heats with actual score data from this judge)
    # Keyed by Heat#number, which is an Integer for whole numbers, so that JavaScript finds "12", not "12.0"
    scored = Score.includes(:heat).where(judge: judge).
      select {|score| score.heat_id.positive? && (score.value || score.comments || score.good || score.bad)}.
      group_by {|score| score.heat.number}

    # Compute missed heats (heats judge should have scored but didn't)
    missed = unfinished_heats(judge, scored, assign_judges)

    # Find unassigned heats (heats with no scores), excluding category-scored categories
    if assign_judges
      # Get category IDs that use category scoring
      category_scored_ids = event.student_judge_assignments ?
        Category.where(use_category_scoring: true).pluck(:id) : []

      # Build query to find heats with no scores
      query = Heat.includes(:scores).where(category: ['Open', 'Closed'], scores: { id: nil })

      # Exclude heats in category-scored categories
      if category_scored_ids.any?
        query = query.joins(:dance).where.not(dances: { closed_category_id: category_scored_ids })
      end

      unassigned = query.distinct.pluck(:number).select {|it| it > 0}
    else
      unassigned = []
    end

    # Pre-load supporting data to avoid N+1 queries in the response hash
    feedbacks_list = Feedback.all.to_a
    categories_list = Category.all.to_a

    # Batch load category score assignments with a single query instead of one per category
    category_scores_raw = Score.where(judge_id: judge.id)
      .where('heat_id < 0')
      .where.not(person_id: nil)
      .pluck(:heat_id, :person_id)
    category_score_assignments_data = categories_list.each_with_object({}) do |cat, hash|
      # heat_id = -category_id, so we filter for heat_id = -cat.id
      hash[cat.id] = category_scores_raw
        .select { |heat_id, _| heat_id == -cat.id }
        .map { |_, person_id| person_id }
        .uniq
    end

    # Return normalized data structure
    data = {
      event: {
        id: event.id,
        name: event.name,
        open_scoring: event.open_scoring,
        closed_scoring: event.closed_scoring,
        multi_scoring: event.multi_scoring,
        solo_scoring: event.solo_scoring,
        heat_range_cat: event.heat_range_cat,
        assign_judges: event.assign_judges,
        backnums: event.backnums,
        track_ages: event.track_ages,
        ballrooms: event.ballrooms,
        column_order: event.column_order,
        judge_comments: event.judge_comments,
        pro_am: event.pro_am,
        student_judge_assignments: event.student_judge_assignments
      },
      judge: {
        id: judge.id,
        name: judge.name,
        display_name: judge.display_name,
        sort_order: judge.sort_order || 'back',
        show_assignments: judge.show_assignments || 'first',
        review_solos: judge&.judge&.review_solos&.downcase,
        present: judge.present?
      },
      heats: heats_data,
      people: people_data,
      studios: studios_data,
      entries: entries_data,
      dances: dances_data,
      ages: ages_data,
      levels: levels_data,
      solos: solos_data,
      formations: formations_data,
      scores: scores_data,
      feedbacks: feedbacks_list.map { |f| { id: f.id, value: f.value, abbr: f.abbr, order: f.order } },
      feedback_errors: validate_feedbacks(feedbacks_list),
      categories: categories_list.map { |c| [c.id, { id: c.id, name: c.name, use_category_scoring: c.use_category_scoring }] }.to_h,
      category_score_assignments: category_score_assignments_data,
      # Heat list specific data
      agenda: agenda,
      unassigned: unassigned,
      scored: scored.transform_keys(&:to_s),  # JSON keys are strings
      missed: missed,
      style: params[:style] || 'radio',
      sort: judge.sort_order || 'back',
      show: judge.show_assignments || 'first',
      combine_open_and_closed: combine_open_and_closed,
      assign_judges_enabled: assign_judges,
      qrcode_path: judge_heatlist_qrcode_path(judge, style: params[:style] || 'radio'),
      heatlist_url: judge_heatlist_url(judge, style: params[:style] || 'radio', sort: judge.sort_order || 'back'),
      # Version metadata for staleness detection (matches version_check endpoint)
      max_updated_at: judge.scoring_version_metadata[:max_updated_at],
      # Server-computed paths (respects RAILS_APP_SCOPE)
      # These are used for action URLs (POST targets, data-* attributes)
      # Navigation links use path helpers in templates but are intercepted by SPA
      paths: {
        feedbacks: feedbacks_path,
        post_score: post_score_path(judge: judge),
        post_feedback: post_feedback_path(judge: judge),
        update_rank: post_score_path(judge: judge),  # Same endpoint as post_score
        start_heat: start_heat_event_index_path,
        sort_scores: sort_scores_path,
        judge_person: person_path(judge),
        judge_toggle_present: toggle_present_person_path(judge),
        show_assignments: show_assignments_person_path(judge),
        root: root_path,
        judge_heatlist: judge_heatlist_path(judge: judge)
      }
    }

    render json: data
  end

  # GET /scores/:judge/version/:heat - Lightweight version check for sync strategy
  def version_check
    heat_number = params[:heat].to_f
    judge = Person.find_by(id: params[:judge].to_i)
    version = judge&.scoring_version_metadata || {}

    render json: {
      heat_number: heat_number,
      max_updated_at: version[:max_updated_at],
      heat_count: version[:heat_count]
    }
  end

  # POST /scores/:judge/batch - Batch score upload for offline sync
  def batch_scores
    judge = Person.find(params[:judge].to_i)
    scores_data = params[:scores] || []

    succeeded = []
    failed = []

    ActiveRecord::Base.transaction do
      scores_data.each do |score_params|
        begin
          heat = Heat.find(score_params[:heat])
          slot = score_params[:slot]&.to_i

          # Find or create score
          score = Score.find_or_create_by(
            judge_id: judge.id,
            heat_id: heat.id,
            slot: slot
          )

          # Update score attributes
          score.value = score_params[:score]
          score.comments = score_params[:comments]
          score.good = score_params[:good]
          score.bad = score_params[:bad]

          # Check if score is empty
          is_empty = score.value.blank? && score.comments.blank? &&
                     score.good.blank? && score.bad.blank?

          if is_empty && Event.current.assign_judges == 0
            # Delete empty scores when not assigning judges
            score.destroy if score.persisted?
          else
            # Save score
            score.save!
          end

          succeeded << { heat_id: heat.id, slot: slot }
        rescue => e
          failed << {
            heat_id: score_params[:heat],
            slot: score_params[:slot]&.to_i,
            error: e.message
          }
        end
      end
    end

    render json: {
      succeeded: succeeded,
      failed: failed
    }
  end

  # GET /scores/:judge/heat/:heat
  def heat
    @event = Event.current
    @judge = Person.find(params[:judge].to_i)
    @number = params[:heat].to_f
    @number = @number.to_i if @number == @number.to_i
    @slot = params[:slot]&.to_i
    @style = params[:style]
    @style = 'radio' if @style.blank?
    # Server-computed paths (respects RAILS_APP_SCOPE)
    @post_feedback_path = post_feedback_path(judge: @judge)
    @post_score_path = post_score_path(judge: @judge)
    @update_rank_path = update_rank_path(judge: @judge)
    @start_heat_path = start_heat_event_index_path
    @feedbacks_path = feedbacks_path
    @judge_person_path = person_path(@judge)
    @judge_toggle_present_path = toggle_present_person_path(@judge)
    @root_path = root_path
    @subjects = Heat.where(number: @number).includes(
      dance: [:multi_children],
      entry: [:age, :level, :lead, :follow],
      scores: []
    ).to_a

    @slot ||= 1 if @subjects.first&.category == 'Multi' and @slot.nil?

    @combine_open_and_closed = @event.heat_range_cat == 1
    @column_order = @event.column_order

    # Handle case where heat doesn't exist
    if @subjects.empty?
      render plain: "Heat #{@number} not found", status: :not_found
      return
    end

    category = @subjects.first.category
    category = 'Open' if category == 'Closed' and @event.closed_scoring == '='

    @heat = @subjects.first

    # Usually one, but solos can share a number. In the same order as other couples.
    @solos = category == 'Solo' ? @subjects.sort_by {|heat| [heat.dance_id, heat.entry.lead.back || 0]} : []

    slots = @slot

    # Only apply scrutineering logic for Multi category heats where all splits are complete
    # (all entries for each dance_id in this heat are contained within this single heat)
    if @heat.category == 'Multi' && @heat.dance.uses_scrutineering? && all_splits_complete?(@subjects, @number)
      @style = 'radio' if params[:style].blank?

      # For multi-dance events, we need to check the parent dance's heat_length
      parent_dance = @heat.dance.multi_dances.first&.parent || @heat.dance
      heat_length = parent_dance.heat_length

      # Set default slot if not already set (for multi-dance child heats)
      @slot ||= 1 if heat_length && heat_length > 0

      # For packed splits, check if ALL splits have ≤8 entries (each goes to finals)
      # For single splits, check total count
      dance_ids = @subjects.map(&:dance_id).uniq
      if dance_ids.length > 1
        # Packed splits: final if largest split has ≤8
        max_split_size = @subjects.group_by(&:dance_id).values.map(&:length).max
        @final = (@slot || 0) > heat_length || max_split_size <= 8
      else
        @final = (@slot || 0) > heat_length || @subjects.length <= 8
      end

      if @final
        # sort subjects by score
        @subjects = final_scores.map(&:heat).uniq
      else
        @callbacks = 6

        # Removed: Treat all slots in preliminary as slot 1 for scoring purposes
        # slots = (1..(heat_length || 1))
      end
    end

    if @subjects.empty?
      @dance = '-'
      @scores = []
    else
      if @subjects.map(&:dance_id).uniq.size == 1
        @dance = "#{@subjects.first.category} #{@subjects.first.dance.name}"
      else
        @dance = "#{@subjects.first.category} #{Heat.shared_name(@subjects)}"
      end
      # Determine scoring type for this heat
      scoring_type = @event.scoring_for(category)

      # Set scores based on scoring type
      @scores = get_scores_for_type(scoring_type)

      if @combine_open_and_closed and %w(Open Closed).include? category
        @dance.sub! /^\w+ /, ''
        # Use the closed scoring setting when combining open/closed
        if category == 'Open'
          @scores = get_scores_for_type(@event.closed_scoring)
        end
      end
    end

    # Check if category scoring is enabled for this heat's category.
    # A final ranks couples, and its ranks are kept by heat.
    category = @heat.dance_category
    @category_scoring_enabled = @event.student_judge_assignments &&
      category&.use_category_scoring && !@final

    if @category_scoring_enabled
      # Store category metadata for use in view and post action
      @category_id = category.base_category.id

      # Build list of all students in this heat (handles amateur couples)
      # Maps heat_id -> array of {student: Person, role: 'lead'/'follow'}
      @heat_students = {}
      student_ids = []

      @subjects.each do |heat|
        students = []
        if heat.entry.lead.type == 'Student'
          students << { student: heat.entry.lead, role: 'lead' }
          student_ids << heat.entry.lead.id
        end
        if heat.entry.follow.type == 'Student'
          students << { student: heat.entry.follow, role: 'follow' }
          student_ids << heat.entry.follow.id
        end
        @heat_students[heat.id] = students if students.any?
      end

      # Load category scores for all students
      category_scores_by_person = Score.where(
        heat_id: -@category_id,
        judge_id: @judge.id,
        person_id: student_ids.uniq
      ).index_by(&:person_id)

      # Expand subjects for amateur couples - each student gets their own row
      expanded_subjects = []
      @subjects.each do |heat|
        students = @heat_students[heat.id] || []

        if students.length == 2
          # Amateur couple - create two entries, one for each student
          students.each do |student_info|
            # Create a wrapper object that looks like a heat but tracks which student
            expanded_subjects << OpenStruct.new(
              id: heat.id,
              number: heat.number,
              dance_id: heat.dance_id,
              dance: heat.dance,
              category: heat.category,
              entry: heat.entry,
              lead: heat.entry.lead,
              follow: heat.entry.follow,
              subject: student_info[:student],  # The student being scored
              student_role: student_info[:role], # 'lead' or 'follow'
              scores: heat.scores,  # Preserve scores association for sorting
              original_heat: heat
            )
          end
        elsif students.length == 1
          # Single student - keep as-is but mark the student
          expanded_subjects << OpenStruct.new(
            id: heat.id,
            number: heat.number,
            dance_id: heat.dance_id,
            dance: heat.dance,
            category: heat.category,
            entry: heat.entry,
            lead: heat.entry.lead,
            follow: heat.entry.follow,
            subject: students.first[:student],
            student_role: students.first[:role],
            scores: heat.scores,  # Preserve scores association for sorting
            original_heat: heat
          )
        end
      end

      @subjects = expanded_subjects

      # Create virtual scores for each subject (student)
      scores = @subjects.map do |subject|
        student_id = subject.subject.id
        cat_score = category_scores_by_person[student_id]
        next unless cat_score

        # Create object that acts like a Score for the view
        OpenStruct.new(
          heat_id: subject.id,
          heat: subject,
          judge_id: @judge.id,
          value: cat_score.good,
          comments: cat_score.comments,
          good: cat_score.good,
          bad: cat_score.bad,
          # Category scores keep a mark from `post` in good; `post_feedback` keeps the overall
          # score (the & and @ scoring styles) in value
          overall: cat_score.value
        )
      end.compact

      # Store assignment info for view (which students have category scores)
      @category_score_assignments = Set.new(category_scores_by_person.keys)

      # Build results map using the subject wrapper's student
      student_results = scores.map {|s| [s.heat, s.value]}.
        select {|heat, value| value}.to_h
    else
      # Per-heat scoring (existing behavior)
      scores = Score.where(judge: @judge, heat: @subjects, slot: slots).all
      student_results = scores.map {|score| [score.heat, score.value]}.
        select {|heat, value| value}.to_h
    end

    # Solos go by heat, even if category scoring lists each student of a couple
    @solo_scores = @solos.empty? ? {} : student_results.to_h {|heat, value| [heat.id, value]}

    @results = {}
    @subjects.each do |subject|
      score = student_results[subject] || ''
      # The table looks up each subject's score, cards the subjects for each score. Styles
      # without predefined scores, such as numbers, have no cards and always show the table.
      if @subjects.first.category != 'Solo' && (@style != 'cards' || @scores.empty?)
        @results[subject] = score
      else
        score = student_results[subject] || ''
        @results[score] ||= []
        @results[score] << subject
      end
    end

    # 1 - 1/2/3/F
    # G - GH/G/S/B
    # # - Number (85, 95, ...)
    # + - Feedback (Needs Work On / Great Job With)
    # & - Number (1-5) and Feedback
    # S - Solo

    @scoring = @heat.category == 'Solo' ? 'S' : @event.scoring_for(@heat.category)

    @good = {}
    @bad = {}
    @value = {}
    unless %w(1 G # S).include? @scoring
      scores.each do |score|
        # For category scoring, score.heat is the subject wrapper (OpenStruct) - use student's person ID
        # For per-heat scoring, score.heat is a Heat model - use heat_id
        category_score = score.heat.is_a?(OpenStruct)
        key = category_score ? score.heat.subject.id : score.heat_id
        @good[key] = score.good
        @bad[key] = score.bad
        @value[key] = category_score ? score.overall : score.value
      end
    end

    @sort = @judge.sort_order || 'back' unless @final
    @show = @judge.show_assignments || 'first'
    @show = 'mixed' unless @event.assign_judges > 0 and @show != 'mixed' && Person.where(type: 'Judge').count > 1

    # Sort and group subjects by ballroom
    @ballrooms_count, @ballrooms = sort_and_group_subjects(@subjects, @judge, @event, @number, @sort, @show, @final)

    @scores << '' unless @scores.length == 0

    if @heat.category == 'Solo'
      @comments = Score.where(judge: @judge, heat: @solos).
        map {|score| [score.heat_id, score.comments]}.to_h
    else
      @comments = Score.where(judge: @judge, heat: @subjects).
        map {|score| [score.heat_id, score.comments]}.to_h
    end

    @style = nil if @style == 'radio'
    # Use params[:style] for navigation to preserve user's original style choice
    # (@style may have been overridden to 'radio' for scrutineering)
    options = {style: params[:style]}

    heats = Heat.all.where(number: 1..).order(:number).group(:number).
      includes(
        dance: [:open_category, :closed_category, :multi_category, {solo_category: :extensions}],
        entry: %i[lead follow],
        solo: %i[category_override]
      ).to_a.sort_by(&:number)

    # The current heat stays even if it's a solo this judge doesn't review (opened directly), so
    # that navigation can step to the heats on either side of it. Fractional heat numbers are
    # Floats: go by the whole part, as the heat list does.
    show_solos = params[:solos] || @judge&.judge&.review_solos&.downcase
    if show_solos == 'none'
      heats = heats.reject {|heat| heat.category == 'Solo' && heat.number != @heat.number}
    elsif show_solos == 'even'
      heats = heats.reject {|heat| heat.category == 'Solo' && heat.number != @heat.number && heat.number.to_i.odd?}
    elsif show_solos == 'odd'
      heats = heats.reject {|heat| heat.category == 'Solo' && heat.number != @heat.number && heat.number.to_i.even?}
    end

    index = heats.index {|heat| heat.number == @heat.number}

    # For multi-dance events, use parent dance's heat_length
    # Only apply slot-based navigation for Multi category heats
    if @heat.category == 'Multi'
      parent_dance = @heat.dance.multi_dances.first&.parent || @heat.dance
      effective_heat_length = parent_dance.heat_length || 0
    else
      effective_heat_length = 0
    end

    max_slots = effective_heat_length
    max_slots *= 2 if @heat.dance.uses_scrutineering? && (!@final || @slot > effective_heat_length)
    if effective_heat_length > 0 and (@slot||0) < max_slots
      @next = judge_heat_slot_path(judge: @judge, heat: @number, slot: (@slot||0)+1, **options)
    else
      @next = index + 1 >= heats.length ? nil : heats[index + 1]
      if @next
        # Only use slot-based navigation for Multi category heats
        if @next.category == 'Multi'
          next_parent = @next.dance.multi_dances.first&.parent || @next.dance
          if next_parent.heat_length
            @next = judge_heat_slot_path(judge: @judge, heat: @next.number, slot: 1, **options)
          else
            @next = judge_heat_path(judge: @judge, heat: @next.number, **options)
          end
        else
          @next = judge_heat_path(judge: @judge, heat: @next.number, **options)
        end
      end
    end

    if effective_heat_length > 0 and (@slot||0) > 1
      @prev = judge_heat_slot_path(judge: @judge, heat: @number, slot: (@slot||2)-1, style: @style, **options)
    else
      @prev = index > 0 ? heats[index - 1] : nil
      if @prev
        # Only use slot-based navigation for Multi category heats
        if @prev.category == 'Multi'
          prev_parent = @prev.dance.multi_dances.first&.parent || @prev.dance
          if prev_parent.heat_length
            max_slots = prev_parent.heat_length || 0
            max_slots *= 2 if @prev.dance.uses_scrutineering? && (Heat.where(number: @prev.number).count > 8)
            @prev = judge_heat_slot_path(judge: @judge, heat: @prev.number, slot: max_slots, **options)
          else
            @prev = judge_heat_path(judge: @judge, heat: @prev.number, **options)
          end
        else
          @prev = judge_heat_path(judge: @judge, heat: @prev.number, **options)
        end
      end
    end

    @style = 'radio' if @style.nil?

    if @style == 'emcee' and @heat.dance.songs.length > 0
      index = Heat.joins(:entry).where(dance_id: @heat.dance_id).distinct.order(:number).pluck(:number).index(@heat.number)
      songs = @heat.dance.songs.ordered.to_a
      @song = songs[index % songs.length]
    end

    @layout = 'mx-0 px-5'
    @nologo = true
    @backnums = @event.backnums
    @track_ages = @event.track_ages

    @assign_judges = @style != 'emcee' && @event.assign_judges > 0 && @heat.category != 'Solo' && Person.where(type: 'Judge').count > 1

    @feedbacks = Feedback.all
    @feedback_errors = validate_feedbacks(@feedbacks)

    # Pre-compute data for heat_header partial
    if @event.assign_judges? && @show == 'mixed' && @judge && @style != 'emcee'
      heats = Heat.joins(:scores).includes(entry: :lead).where(number: @heat.number, scores: {judge_id: @judge.id}).to_a
      unassigned = Heat.where(number: @heat.number).includes(entry: :lead).left_joins(:scores).where(scores: { id: nil }).to_a
      first_day = @event.first_day
      early = first_day ? Heat.includes(entry: :lead).joins(:scores).
        where(number: @heat.number, scores: { updated_at: ...first_day }).distinct.to_a : []
      heats = (heats + early + unassigned).uniq.sort_by {|heat| heat.entry.lead.back || Float::INFINITY}

      # Compute judge_backs_display
      @judge_backs_html = heats.map do |heat|
        color = if unassigned.include?(heat)
          "text-red-400"
        elsif early.include?(heat)
          "text-gray-400"
        else
          "text-black"
        end
        "<a href='#heat_#{heat.id}' class='#{color}'>#{heat.entry.lead.back}</a>"
      end.join(' ')
    end

    # Pre-compute heat_dance_slot_display
    if @heat.dance.heat_length
      @heat_slot_display = if !@heat.dance.semi_finals
        "Dance #{@slot} of #{@heat.dance.heat_length}:"
      elsif !@final
        "Semi-final #{@slot} of #{@heat.dance.heat_length}:"
      else
        slot_number = @slot > @heat.dance.heat_length ? @slot - @heat.dance.heat_length : @slot
        "Final #{slot_number} of #{@heat.dance.heat_length}:"
      end
    end

    # Pre-compute heat_multi_dance_names
    if @slot
      slots = @heat.dance.multi_children.group_by(&:slot)
      if slots.length > 1 && slots[@slot]
        @multi_dance_names = slots[@slot].sort_by { |multi| multi.dance.order }.map { |multi| multi.dance.name }.join(' / ')
      elsif slots.values.last&.length == @heat.dance.heat_length
        multi = slots.values.last&.sort_by { |multi| multi.dance.order }&.[]((@slot - 1) % @heat.dance.heat_length)
        @multi_dance_names = multi&.dance&.name
      elsif slots.values.last
        @multi_dance_names = slots.values.last.sort_by { |multi| multi.dance.order }.map { |multi| multi.dance.name }.join(' / ')
      elsif @heat.dance.heat_length
        @multi_dance_names = "DJ's choice"
      end
    end

    # Pre-compute scoring_instruction_text
    @scoring_instructions = if @heat.category == 'Solo'
      "Tab to or click on comments or score to edit.  Press escape or click elsewhere to save."
    elsif @final
      "Drag and drop entries to rank them from first to last place. The order shown is the current ranking."
    elsif @style != 'radio'
      <<~HTML.strip
        Scoring can be done multiple ways:
        <ul class="list-disc ml-4">
          <li>Drag and drop: Drag an entry box to the desired score.</li>
          <li>Point and click: Clicking on a entry back and then clicking on score.  Clicking on the back number again unselects it.</li>
          <li>Keyboard: tab to the desired entry back, then move it up and down using the keyboard.  Clicking on escape unselects the back.</li>
        </ul>
      HTML
    elsif @event.scoring_for(@heat.category) == '#'
      "Enter scores in the right most column.  Tab to move to the next entry."
    elsif @event.scoring_for(@heat.category) == '+'
      <<~HTML.strip
        Buttons on the left are used to indicated areas where the couple did well and will show up as <span class="good mx-0"><span class="open-fb selected px-2 mx-0">green</span></span> when selected.</li>
        <li>Buttons on the right are used to indicate areas where the couple need improvement and will show up as <span class="bad mx-0"><span class="open-fb selected px-2 mx-0">red</span></span> when selected.
      HTML
    else
      "Click on the <em>radio</em> buttons on the right to score a couple.  The last column, with a dash (<code>-</code>), means the couple hasn't been scored / didn't participate."
    end

    # Pre-compute navigation_instruction_text
    base_text = "Clicking on the arrows at the bottom corners will advance you to the next or previous heats. Left and right arrows on the keyboard may also be used"
    suffix = if @heat.category == 'Solo'
      " when not editing comments or score"
    elsif @event.scoring_for(@heat.category) == '#'
      " when not entering scores"
    else
      ""
    end
    @navigation_instructions = "#{base_text}#{suffix}. Swiping left and right on mobile devices and tablets also work."

    # Pre-compute showcase_logo
    @showcase_logo = "/#{EventController.logo}"

    # Pre-compute navigation footer data
    @judge_display_name = @judge.display_name
    @judge_present = @judge.present?
    # @judge_person_path and @judge_toggle_present_path are set earlier in the action
    @judge_heatlist_path = judge_heatlist_path(judge: @judge, style: @style)
  end

  def post
    judge = Person.find(params[:judge].to_i)
    heat = Heat.find(params[:heat].to_i)
    slot = params[:slot]&.to_i

    if heat.dance.uses_scrutineering? && slot
      # For multi-dance events, use parent dance's heat_length
      parent_dance = heat.dance.multi_dances.first&.parent || heat.dance
      heat_length = parent_dance.heat_length

      subject_count = Heat.where(number: heat.number).count
      final = slot > heat_length || subject_count <= 8

      # Removed: Treat all slots in preliminary as slot 1 for scoring purposes
      # slot = 1 unless final
    end

    # Check if category scoring is enabled for this heat
    category = heat.dance_category
    category_scoring_enabled = Event.current.student_judge_assignments &&
      category&.use_category_scoring

    if category_scoring_enabled
      # Category scoring: save to category score
      # Determine which student this heat is for
      student = if params[:student_id]
        # Use student_id from frontend (for amateur couples)
        Person.find(params[:student_id].to_i)
      elsif heat.entry.lead.type == 'Student'
        heat.entry.lead
      elsif heat.entry.follow.type == 'Student'
        heat.entry.follow
      end

      unless student
        render json: { error: 'No student found for category scoring' }, status: :unprocessable_content
        return
      end

      retry_transaction do
        score = Score.find_or_create_by(
          judge_id: judge.id,
          heat_id: -category.base_category.id,  # Negative ID for category scores, shared by all its parts
          person_id: student.id
        )

        if ApplicationRecord.readonly?
          render json: 'database is readonly', status: :service_unavailable
        elsif params[:comments]
          if params[:comments].empty?
            score.comments = nil
          else
            score.comments = params[:comments]
          end

          keep = score.good || (!score.comments.blank?) || Event.current.assign_judges > 0
          if keep ? score.save : score.delete
            render json: score.as_json
          else
            render json: score.errors, status: :unprocessable_content
          end
        elsif not params[:score].blank? or not score.comments.blank? or Event.current.assign_judges > 0
          # Category scores store numeric value in 'good' field
          score.good = params[:score]

          if score.save
            render json: score.as_json
          else
            render json: score.errors, status: :unprocessable_content
          end
        else
          score.destroy
          render json: score
        end
      end
    else
      # Per-heat scoring (existing behavior)
      retry_transaction do
        score = Score.find_or_create_by(judge_id: judge.id, heat_id: heat.id, slot: slot)

        # Solo heats with 4-part scoring use JSON to store multiple named scores
        parts = nil
        if params[:name] && heat.category == 'Solo' && Event.current.solo_scoring == '4'
          parts = score.value&.start_with?('{') ? JSON.parse(score.value) : {}
          parts[params[:name]] = params[:score]
        end

        # Clearing one part leaves the others
        scored = parts ? parts.values.any?(&:present?) : params[:score].present?

        if ApplicationRecord.readonly?
          render json: 'database is readonly', status: :service_unavailable
        elsif params[:comments]
          if params[:comments].empty?
            score.comments = nil
          else
            score.comments = params[:comments]
          end

          keep = score.good || score.bad || (!score.comments.blank?) || score.value || Event.current.assign_judges > 0
          if keep ? score.save : score.delete
            render json: score.as_json
          else
            render json: score.errors, status: :unprocessable_content
          end
        elsif scored or not score.comments.blank? or Event.current.assign_judges > 0
          # All other scoring types (including solo with single score) store plain values
          score.value = parts ? parts.to_json : params[:score]

          if score.save
            render json: score.as_json
          else
            render json: score.errors, status: :unprocessable_content
          end
        else
          score.destroy
          render json: score
        end
      end
    end
  end

  def update_rank
    @judge = Person.find(params[:judge].to_i)
    from_heat_id = params[:source].to_i
    to_heat_id = params[:target].to_i

    # Get slot from parent container if available
    @slot = nil
    if params[:id] && params[:id].match(/slot-(\d+)/)
      @slot = $1.to_i
    end

    from_heat = Heat.find_by(id: from_heat_id)
    to_heat = Heat.find_by(id: to_heat_id)
    @number = from_heat&.number || 0

    # Check if source and target are in the same split (for packed multi-dance heats)
    if from_heat && to_heat && from_heat.dance_id != to_heat.dance_id
      # Cannot reorder across splits - silently ignore
      head :ok
      return
    end

    retry_transaction do
      @subjects = Heat.where(number: @number).includes(
        dance: [:multi_children],
        entry: [:age, :level, :lead, :follow]
      ).to_a

      @heat = @subjects.first

      scores = final_scores

      # For packed splits, only consider scores within the same split
      if @packed_splits && from_heat
        split_heat_ids = @splits[from_heat.dance_id]&.map(&:id) || []
        scores = scores.select { |s| split_heat_ids.include?(s.heat_id) }
      end

      # Find the scores
      from_score = scores.find { |score| score.heat_id == from_heat_id }
      to_score = scores.find { |score| score.heat_id == to_heat_id }

      if from_score && to_score
        from_rank = from_score.value.to_i
        to_rank = to_score.value.to_i

        # Get scores in the affected range and rotate their ranks
        if from_rank > to_rank
          # Moving up (e.g., 5 to 2)
          affected_scores = scores.select { |s| s.value.to_i >= to_rank && s.value.to_i <= from_rank }
          new_ranks = affected_scores.map { |s| s.value.to_i }.rotate(1)
        else
          # Moving down (e.g., 2 to 5)
          affected_scores = scores.select { |s| s.value.to_i >= from_rank && s.value.to_i <= to_rank }
          new_ranks = affected_scores.map { |s| s.value.to_i }.rotate(-1)
        end

        # Update all affected scores with their new ranks
        affected_scores.zip(new_ranks).each do |score, new_rank|
          score.update!(value: new_rank.to_s)
        end

        # Re-sort subjects by score (respecting splits if packed)
        if @packed_splits
          # Re-run final_scores to get properly ordered subjects
          final_scores
          @subjects = @splits.values.flatten
        else
          @subjects = scores.to_a.map {|score| [score.value.to_i, score]}.sort
            .map {|value, score| score.heat}.uniq
        end
      end
    end

    # Reload heat data and render updated partial
    @track_ages = Event.current.track_ages
    @column_order = Event.current.column_order
    @combine_open_and_closed = Event.current.heat_range_cat == 1
    @update_rank_path = update_rank_path(judge: @judge)

    render turbo_stream: turbo_stream.replace("rank-heat-container",
      partial: "scores/rank_heat",
      locals: { judge: @judge, subjects: @subjects, column_order: @column_order, combine_open_and_closed: @combine_open_and_closed })
  end

  def post_feedback
    judge = Person.find(params[:judge].to_i)
    heat = Heat.find(params[:heat].to_i)
    slot = params[:slot]&.to_i

    # Check if category scoring is enabled for this heat
    category = heat.dance_category
    category_scoring_enabled = Event.current.student_judge_assignments &&
      category&.use_category_scoring

    retry_transaction do
    if category_scoring_enabled
      # Category scoring: save to category score
      student = if params[:student_id]
        # Use student_id from frontend (for amateur couples)
        Person.find(params[:student_id].to_i)
      elsif heat.entry.lead.type == 'Student'
        heat.entry.lead
      elsif heat.entry.follow.type == 'Student'
        heat.entry.follow
      end

      unless student
        render json: { error: 'No student found for category scoring' }, status: :unprocessable_content
        return
      end

      score = Score.find_or_create_by(
        judge_id: judge.id,
        heat_id: -category.base_category.id,  # Negative ID for category scores, shared by all its parts
        person_id: student.id
      )
    else
      # Per-heat scoring
      score = Score.find_or_create_by(judge_id: judge.id, heat_id: heat.id, slot: slot)
    end

    if ApplicationRecord.readonly?
      render json: 'database is readonly', status: :service_unavailable
    else
      if params.include? :good
        feedback = score.good.to_s.split(' ')
        unless feedback.delete(params[:good])
          feedback << params[:good]
          feedback.sort!
        end
        score.good = feedback.empty? ? nil : feedback.join(' ')

        feedback = score.bad.to_s.split(' ')
        if feedback.delete(params[:good])
          score.bad = feedback.empty? ? nil : feedback.join(' ')
        end
      elsif params.include? :bad
        feedback = score.bad.to_s.split(' ')
        unless feedback.delete(params[:bad])
          feedback << params[:bad]
          feedback.sort!
        end
        score.bad = feedback.empty? ? nil : feedback.join(' ')

        feedback = score.good.to_s.split(' ')
        if feedback.delete(params[:bad])
          score.good = feedback.empty? ? nil : feedback.join(' ')
        end
      elsif params.include? :value
        if score.value == params[:value]
          score.value = nil
        else
          score.value = params[:value]
        end
      else
        render json: params, status: :bad_request
        return
      end

      keep = score.good || score.bad || (!score.comments.blank?) || score.value || Event.current.assign_judges > 0

      if keep ? score.save : score.delete
        render json: score.as_json
      else
        render json: score.errors, status: :unprocessable_content
      end
    end
    end
  end

  # GET /scores or /scores.json
  def index
    @scores = Score.all
  end

  def by_level
    setup_score_view_params
    @event = Event.current
    @tabulator = ScoreTabulator.new(@event)
    levels = Level.order(:id).all

    @last_score_update = Score.maximum(:updated_at)

    template1 = ->() {
      levels.map {|level| [level, {}]}.to_h
    }

    @scores = {
      'Followers' => template1[],
      'Leaders' => template1[],
      'Couples' => template1[]
    }

    people = Person.where(type: 'Student').
      map {|person| [person.id, person]}.to_h
    levels = Level.all.map {|level| [level.id, level]}.to_h

    student_results.each do |group, scores|
      scores.each do |(score, category, *students), count|
        students = students.map {|student| people[student]}

        if students.length == 1
          level = levels[students.first.level_id]
        else
          level = levels[students.map {|student| student.level_id}.max]
        end

        results = (@scores[group][level][students] ||= @tabulator.empty_counts.merge('points' => 0))

        placement = @tabulator.tabulate(score, category)
        next unless placement

        results[placement[:category]][placement[:index]] += count if placement[:index]
        results['points'] += count * placement[:points]
      end
    end

    unless @details
      @results = {}
      @scores.each do |group, levels|
        levels.each do |level, students|
          @results[level] ||= {}
          @results[level][group] = students
        end
      end
    end

    if request.post?
      partial_name = @details ? 'scores/details/by_level' : 'by_level'
      render turbo_stream: turbo_stream.replace("scores-by-level",
        render_to_string(partial: partial_name, layout: false)
      )
    end
  end

  def by_studio
    @event = Event.current
    @tabulator = ScoreTabulator.new(@event)
    levels = Level.order(:id).all
    total = Struct.new(:name).new('Total')

    @last_score_update = Score.maximum(:updated_at)

    @scores = levels.map {|level| [level, {}]}.to_h
    @scores[total] = {}

    people = Person.where(type: 'Student').
      map {|person| [person.id, person]}.to_h
    levels = Level.all.map {|level| [level.id, level]}.to_h

    student_results.each do |group, scores|
      scores.each do |(score, category, *students), count|
        students = students.map {|student| people[student]}
        count = count.to_f / students.length

        students.each do |student|
          level = student.level
          studio = student.studio.name

          @scores[level][studio] ||= @tabulator.empty_counts.merge('points' => 0, 'count' => 0)
          @scores[total][studio] ||= @tabulator.empty_counts.merge('points' => 0, 'count' => 0)

          placement = @tabulator.tabulate(score, category)
          next unless placement && placement[:points] > 0

          points = count * placement[:points]

          [@scores[level][studio], @scores[total][studio]].each do |results|
            results[placement[:category]][placement[:index]] += count if placement[:index]
            results['count'] += count
            results['points'] += points
          end
        end
      end
    end

    @scores.each do |level, studios|
      studios.each do |name, results|
        if results['count'] == 0 || results['points'] == nil
          results['avg'] = 0
        else
          results['avg'] = results['points'].to_f / results['count']
        end
      end
    end

    if request.post?
      render turbo_stream: turbo_stream.replace("scores-by-studio",
        render_to_string(partial: 'by_studio', layout: false)
      )
    end
  end

  def by_age
    setup_score_view_params
    @event = Event.current
    @tabulator = ScoreTabulator.new(@event)
    ages = Age.order(:id).all

    template1 = ->() {
      ages.map {|age| [age, {}]}.to_h
    }

    @scores = {
      'Followers' => template1[],
      'Leaders' => template1[],
      'Couples' => template1[]
    }

    people = Person.where(type: 'Student').
      map {|person| [person.id, person]}.to_h
    ages = Age.all.map {|age| [age.id, age]}.to_h

    student_results.each do |group, scores|
      scores.each do |(score, category, *students), count|
        students = students.map {|student| people[student]}

        if students.length == 1
          age = ages[students.first.age_id]
        else
          age = ages[students.map {|student| student.age_id || 0 }.max]
        end

        age ||= ages.first.last

        results = (@scores[group][age][students] ||= @tabulator.empty_counts.merge('points' => 0))

        placement = @tabulator.tabulate(score, category)
        next unless placement

        results[placement[:category]][placement[:index]] += count if placement[:index]
        results['points'] += count * placement[:points]
      end
    end

    unless @details
      @results = {}
      @scores.each do |group, ages|
        ages.each do |age, students|
          @results[age] ||= {}
          @results[age][group] = students
        end
      end
    end

    if request.post?
      partial_name = @details ? 'scores/details/by_age' : 'by_age'
      render turbo_stream: turbo_stream.replace("scores-by-age",
        render_to_string(partial: partial_name, layout: false)
      )
    end
  end

  def multis
    setup_score_view_params
    event = Event.current
    @multi_scoring = event.multi_scoring

    # Get canonical multi-dances (positive order) to establish the dance groups
    canonical_dances = Dance.where.not(multi_category_id: nil).where(order: 1..).ordered

    @score_range = get_scores_for_type(@multi_scoring)

    @scores = {}
    @scrutineering_results = {}
    @split_names = {}
    @scrutineering_eligible = {}

    canonical_dances.each do |canonical_dance|
      # Find all splits for this dance (including itself)
      all_splits = Dance.where(name: canonical_dance.name)
        .includes(multi_children: :dance, heats: [{entry: [:lead, :follow]}, :scores])

      all_splits.each do |dance|
        # Skip dances with no heats
        next unless dance.heats.where.not(number: ..0).exists?

        @scores[dance] = {}

        # Get split name from MultiLevel if exists
        ml = MultiLevel.find_by(dance_id: dance.id)
        @split_names[dance.id] = ml&.name

        # Check if this dance is scrutineering-eligible:
        # 1. Must have semi_finals enabled
        # 2. All entries must be in a single heat (split is "complete")
        heat_numbers = dance.heats.where.not(number: ..0).pluck(:number).uniq
        @scrutineering_eligible[dance.id] = dance.semi_finals? && heat_numbers.length == 1

        # Check if this dance uses semi-finals
        if @scrutineering_eligible[dance.id]
          # Check if there are any scores for this dance
          total_scores = dance.heats.joins(:scores).count

          if total_scores > 0
            # Use scrutineering rankings
            summary, ranks = dance.scrutineering
            @scrutineering_results[dance] = {
              summary: summary,
              ranks: ranks
            }

            # Only show entries that have been ranked and have complete summary data
            # Filter out entries with no ranking, invalid ranks, or empty summaries
            ranks.select { |entry_id, rank| rank && rank > 0 && rank < 999 && summary[entry_id] && !summary[entry_id].empty? }.each do |entry_id, rank|
              entry = Entry.find(entry_id)
              @scores[dance][entry] = {
                'Multi' => @score_range.map {0},
                'points' => 0,
                'rank' => rank,
                'summary' => summary[entry_id] || {}
              }
            end
          end
        else
          # Use regular scoring
          dance.heats.map(&:scores).flatten.group_by {|score| score.heat.entry}.map do |entry, scores|
            @scores[dance][entry] = {
              'Multi' => @score_range.map {0},
              'points' => 0
            }

            scores.each do |score|
              if @multi_scoring == '#'
                @scores[dance][entry]['points'] += score.value.to_i
              else
                value = @score_range.index score.value
                if value
                  @scores[dance][entry]['Multi'][value] += 1
                  @scores[dance][entry]['points'] += WEIGHTS[value]
                end
              end
            end
          end
        end
      end
    end

    if request.post?
      partial_name = @details ? 'scores/details/multis' : 'multis'
      render turbo_stream: turbo_stream.replace("multis-scores",
        render_to_string(partial: partial_name, layout: false)
      )
    end
  end

  def skating
    @dance = Dance.find(params[:dance_id])
    
    unless @dance.semi_finals?
      redirect_to scores_multis_path, alert: "This dance does not use skating system calculations."
      return
    end
    
    # Set up column order for consistent display
    event = Event.current
    @column_order = event.column_order
    @last_score_update = Score.maximum(:updated_at)
    
    # Get the detailed calculation steps
    summary, ranks, @explanations = @dance.scrutineering(with_explanations: true)
    
    # Convert to display format matching multis view
    @scrutineering_results = {
      summary: summary,
      ranks: ranks
    }
    
    # Build scores display for consistency with existing templates
    @scores = {}
    @scores[@dance] = {}
    
    ranks.select { |entry_id, rank| rank && rank > 0 && rank < 999 && summary[entry_id] && !summary[entry_id].empty? }.each do |entry_id, rank|
      entry = Entry.find(entry_id)
      @scores[@dance][entry] = {
        'rank' => rank,
        'summary' => summary[entry_id] || {}
      }
    end
    
    # Get dance names for proper display
    @dance_names = {}
    @dance.multi_children.includes(:dance).each_with_index do |child, index|
      @dance_names[child.dance.name] = child.dance.name
    end

    # Get split name if this is a split dance
    @split_name = @dance.multi_levels.first&.name
    
    # Handle POST requests for live updates
    if request.post?
      render turbo_stream: turbo_stream.replace("skating-content",
        partial: 'scores/skating_content',
        locals: { 
          dance: @dance,
          scores: @scores,
          scrutineering_results: @scrutineering_results,
          explanations: @explanations,
          column_order: @column_order
        }
      )
    end
  end

  def pros
    @event = Event.current
    scores = Score.joins(heat: {entry: [:lead, :follow]}).where(lead: {type: 'Professional'}, follow: {type: 'Professional'})
    hscores = scores.group_by {|score| score.heat.number}
    dances = hscores.values.map(&:first).map {|score| [score.heat.number, score.heat.dance.name]}.to_h
    categories = hscores.values.map(&:first).map {|score| [score.heat.number, score.heat.dance_category.name]}.to_h

    if categories.values.uniq.length >= dances.values.uniq.length
      names = categories
    else
      names = dances
    end

    # Determine scoring type based on heat category
    heat_category = scores.first&.heat&.category || 'Open'
    @score_range = get_scores_for_type(@event.scoring_for(heat_category))

    @scores = {}
    hscores.each do |number, scores|
      name = names[number]
      @scores[name] = {}

      scores.each do |score|
        entry = score.heat.entry

        @scores[name][entry] ||= {
          'Values' => @score_range.map {0},
          'points' => 0
        }

        value = @score_range.index score.value
        if value
          @scores[name][entry]['Values'][value] += 1
          @scores[name][entry]['points'] += WEIGHTS[value]
        end
      end
    end

    if request.post?
      render turbo_stream: turbo_stream.replace("pros-scores",
        render_to_string(partial: 'pros', layout: false)
      )
    end
  end

  def instructor
    @event = Event.current
    @tabulator = ScoreTabulator.new(@event)

    people = Person.where(type: 'Professional').
      map {|person| [person.id, person]}.to_h

    # An event can collect feedback for one category and placements for the
    # other -- open heats scored 1/2/3/F while closed heats are scored 1-5 with
    # feedback, say -- so both tables are built when both apply.
    @feedback_scores = @event.any_feedback_scoring? ? instructor_feedback(people) : nil
    @placement_scores = @tabulator.points? ? instructor_placements(people) : nil

    @feedback_items = Feedback.items(@event.feedback_style) if @feedback_scores

    if request.post?
      render turbo_stream: turbo_stream.replace("instructor-scores",
        render_to_string(partial: 'instructors', layout: false)
      )
    end
  end

  def sort
    judge = Judge.find_or_create_by(person_id: params[:judge])
    judge.update! sort: params[:sort]
    style = params[:style]
    style = nil if style == 'radio' || style == ''
    if params[:show].blank?
      redirect_to judge_heatlist_path(judge: params[:judge], style: style)
    else
      redirect_to judge_heatlist_path(judge: params[:judge], style: style)
    end
  end

  # GET /scores/1 or /scores/1.json
  def show
  end

  # GET /scores/new
  def new
    @score ||= Score.new
  end

  # GET /scores/1/edit
  def edit
  end

  # POST /scores or /scores.json
  def create
    @score = Score.new(score_params)

    respond_to do |format|
      if @score.save
        format.html { redirect_to score_url(@score), notice: "Score was successfully created." }
        format.json { render :show, status: :created, location: @score }
      else
        new
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @score.errors, status: :unprocessable_content }
      end
    end
  end

  # PATCH/PUT /scores/1 or /scores/1.json
  def update
    respond_to do |format|
      if @score.update(score_params)
        format.html { redirect_to score_url(@score), notice: "Score was successfully updated." }
        format.json { render :show, status: :ok, location: @score }
      else
        edit
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @score.errors, status: :unprocessable_content }
      end
    end
  end

  # DELETE /scores/1 or /scores/1.json
  def destroy
    @score.destroy

    respond_to do |format|
      format.html { redirect_to scores_url, notice: "Score was successfully destroyed." }
      format.json { head :no_content }
    end
  end

  # POST /scores/reset
  def reset
    Score.delete_all
    redirect_to settings_event_index_path(tab: 'Advanced'), notice: 'Scores were successfully reset.'
  end

  def comments
    @comments = Score.includes(:judge, :person, heat: {entry: [lead: :studio, follow: :studio]}).where.not(comments: nil).
      map do |score|
        # for all of a category, rather than for a heat
        if score.category_score?
          category = Category.find_by(id: score.actual_category_id)
          next [[nil, category&.name, score.person&.name, nil, score.person&.studio&.name, score.judge.name, score.comments]]
        end

        scores = []

        if score.heat.entry.lead.type == 'Student'
          scores << [score.heat.number, score.heat.dance.name, score.heat.entry.lead.name, score.heat.entry.follow.name, score.heat.entry.lead.studio.name, score.judge.name, score.comments]
        end

        if score.heat.entry.follow.type == 'Student'
          scores << [score.heat.number, score.heat.dance.name, score.heat.entry.follow.name, score.heat.entry.lead.name, score.heat.entry.follow.studio.name, score.judge.name, score.comments]
        end

        scores
      end.flatten(1).sort_by { |row| [row.first || 0, *row.drop(1).map(&:to_s)] }

    respond_to do |format|
      format.html
      format.csv
      format.json
    end
  end

  def unscored
    # Get heats with no scores at all
    heats_without_scores = Heat.left_joins(:scores)
      .where(scores: { id: nil })
      .where.not(number: nil)
      .where.not(number: 0)

    # Get heats with scores but all fields are null
    heats_with_empty_scores = Heat.joins(:scores)
      .where(scores: { value: nil, comments: nil, good: nil, bad: nil })
      .where.not(number: nil)
      .where.not(number: 0)

    # Combine both sets of heats
    heat_ids = heats_without_scores.pluck(:id) + heats_with_empty_scores.pluck(:id)

    @unscored_heats = Heat.where(id: heat_ids.uniq)
      .includes(entry: [:lead, :follow], scores: :judge)
      .order(:number)

    # Get the column order setting from the event
    @column_order = Event.current.column_order

    respond_to do |format|
      format.html
      format.csv
    end
  end

  private
    # Check if all splits (dance_ids) in this heat are complete
    # (i.e., all entries for each dance_id are contained within this single heat)
    def all_splits_complete?(subjects, heat_number)
      dance_ids = subjects.map(&:dance_id).uniq
      dance_ids.all? do |dance_id|
        heat_numbers = Heat.where(dance_id: dance_id).where('number > 0').pluck(:number).uniq
        heat_numbers == [heat_number]
      end
    end

    # Numbers of the heats this judge has yet to finish, as Heat#number gives them. When judges are
    # assigned couples, only a judge's own couples count.
    # scored: this judge's scores that say something, by heat number
    def unfinished_heats(judge, scored, assigned)
      multi = Heat.where(category: 'Multi', number: 1..).distinct.pluck(:number)
      multi = Heat.where(number: multi).order(:id).includes(dance: { multi_dances: :parent }).to_a.group_by(&:number)

      if assigned && Score.where(judge: judge).any?
        mine = Score.includes(:heat).where(judge: judge, heat_id: 1..).group_by { |score| score.heat.number }
        unfinished = mine.reject do |number, scores|
          given = scores.select { |score| score.value || score.good || score.bad }
          if multi[number]
            ids = scores.map(&:heat_id)
            multi_scored?(multi[number], given, couples: multi[number].select { |heat| ids.include? heat.id })
          else
            given.length == scores.length
          end
        end

        unfinished.keys + Solo.includes(:heat).map { |solo| solo.heat.number }.reject { |number| scored[number] }
      else
        couples = Heat.where(number: 1..).pluck(:number, :id).group_by(&:first)
        couples.transform_keys { |number| number.to_i == number ? number.to_i : number }.reject do |number, ids|
          scores = scored[number]
          next false unless scores
          next multi_scored?(multi[number], scores) if multi[number]
          (ids.map(&:last) - scores.map(&:heat_id)).empty?
        end.keys
      end
    end

    # Has a judge scored every dance of a multi-dance heat?
    def multi_scored?(heats, scores, couples: heats)
      dance = heats.first.dance
      length = (dance.multi_dances.first&.parent || dance).heat_length if heats.first.category == 'Multi'
      slots = scores.group_by(&:heat_id).transform_values { |list| list.map(&:slot) }

      # One score each
      return couples.all? { |heat| slots[heat.id] } unless length&.positive?

      # With a semi-final, couples without a score weren't called back. Opening a final ranks everybody
      # in it, so it's enough that each dance of both has scores.
      if heats.group_by(&:dance_id).values.map(&:length).max > 8 && dance.uses_scrutineering? &&
          all_splits_complete?(heats, heats.first.number)
        return ((1..length * 2).to_a - scores.map(&:slot)).empty?
      end

      # A score without a slot is for the whole heat
      couples.all? do |heat|
        slots[heat.id] && (slots[heat.id].include?(nil) || ((1..length).to_a - slots[heat.id]).empty?)
      end
    end

    # Setup instance variables for heatlist view (shared by heatlist and spa actions)
    def setup_heatlist_data
      event = Event.current
      @judge ||= Person.find(params[:judge].to_i)
      @style ||= params[:style]
      @sort = @judge.sort_order
      @show = @judge.show_assignments
      @assign_judges = event.assign_judges? && @style != 'emcee' && Person.where(type: 'Judge').count > 1

      @heats = Heat.all.where(number: 1..).order(:number).group(:number).includes(
        dance: [:open_category, :closed_category, :multi_category, {solo_category: :extensions}],
        entry: %i[lead follow],
        solo: %i[category_override]
      ).to_a.sort_by(&:number)
      @combine_open_and_closed = event.heat_range_cat == 1

      # Build agenda hash for category headers - show category at first occurrence
      @agenda = {}
      last_category = nil
      @heats.each do |heat|
        category = heat.dance_category
        if category != last_category
          cat_name = category&.name || 'Uncategorized'
          @agenda[heat.number] = cat_name
          last_category = category
        end
      end

      # Keyed by Heat#number, which is an Integer for whole numbers: 12, not 12.0, as hash keys differ
      @scored = Score.includes(:heat).where(judge: @judge).
        select {|score| score.heat_id.positive? && (score.value || score.comments || score.good || score.bad)}.
        group_by {|score| score.heat.number}
      @missed = unfinished_heats(@judge, @scored, @assign_judges)

      @show_solos = @judge&.judge&.review_solos&.downcase

      @heatlist_url = judge_heatlist_url(@judge, style: @style, sort: @sort)
      @qrcode_path = judge_heatlist_qrcode_path(@judge, style: @style)

      # Server-computed paths (respects RAILS_APP_SCOPE)
      @judge_person_path = person_path(@judge)
      @sort_scores_path = sort_scores_path
      @show_assignments_path = show_assignments_person_path(@judge)

      @browser_warn = browser_warn

      # Find unassigned heats, excluding category-scored categories
      if @assign_judges
        # Get category IDs that use category scoring
        category_scored_ids = event.student_judge_assignments ?
          Category.where(use_category_scoring: true).pluck(:id) : []

        # Build query to find heats with no scores
        query = Heat.includes(:scores).where(category: ['Open', 'Closed'], scores: { id: nil })

        # Exclude heats in category-scored categories
        if category_scored_ids.any?
          query = query.joins(:dance).where.not(dances: { closed_category_id: category_scored_ids })
        end

        @unassigned = query.distinct.pluck(:number).select {|it| it > 0}
      else
        @unassigned = []
      end
    end

    # Use callbacks to share common setup or constraints between actions.
    def set_score
      @score = Score.find(params[:id])
    end

    # Only allow a list of trusted parameters through.
    def score_params
      params.require(:score).permit(:judge_id, :heat_id, :value)
    end
    
    def get_scores_for_type(scoring_type)
      case scoring_type
      when '1'
        %w(1 2 3 F)
      when 'G'
        %w(B S G GH).reverse
      when '#'
        [] # Number scoring doesn't use predefined scores
      when '+', '&', '@'
        [] # Feedback scoring doesn't use predefined scores
      else
        %w(1 2 3 F) # default
      end
    end

    def student_results
      event = Event.current
      strict = event.strict_scoring

      if not strict
        additional = {
          followers: nil,
          leaders: nil,
          couples: nil
        }
      elsif event.track_ages
        additional = {
          followers: 'follow.level_id = entries.level_id and follow.age_id = entries.age_id',
          leaders: 'lead.level_id = entries.level_id and lead.age_id = entries.age_id',
          couples: 'MAX(lead.level_id, follow.level_id) = entries.level_id and MIN(lead.age_id, follow.age_id) = entries.age_id'
        }
      else
        additional = {
          followers: 'follow.level_id = entries.level_id',
          leaders: 'lead.level_id = entries.level_id',
          couples: 'MAX(lead.level_id, follow.level_id) = entries.level_id'
        }
      end

      # Keys are [value, heat category, *student ids].  The category is what lets
      # the reports tell an open score from a closed one: the two styles can use
      # the same alphabet -- 1/2/3 means a placement in an open heat and a
      # quality score in a closed one under "Number (1-5) and Feedback".
      {
        'Followers' => Score.joins(heat: {entry: [:lead, :follow]}).
          group(:value, 'heat.category', :follow_id).
          where(follow: {type: 'Student'}, lead: {type: 'Professional'}).
          where(additional[:followers]).
          count(:value),
        'Leaders' => Score.joins(heat: {entry: [:lead, :follow]}).
          group(:value, 'heat.category', :lead_id).
          where(lead: {type: 'Student'}, follow: {type: 'Professional'}).
          where(additional[:leaders]).
          count(:value),
        'Couples' => Score.joins(heat: {entry: [:lead, :follow]}).
          group(:value, 'heat.category', :follow_id, :lead_id).
          where(lead: {type: 'Student'}, follow: {type: 'Student'},
            heat: {category: ['Open', 'Closed']}).
          where(additional[:couples]).
          count(:value)
       }
    end

    # Tallies of the feedback each instructor collected, keyed by person.
    def instructor_feedback(people)
      scores = {}

      instructor_feedback_results.each do |instructor_id, good, bad|
        person = people[instructor_id]
        next unless person

        scores[person] ||= { 'heats' => 0, 'good' => Hash.new(0), 'bad' => Hash.new(0) }
        scores[person]['heats'] += 1
        good.to_s.split.each { |abbr| scores[person]['good'][abbr] += 1 } if good.present?
        bad.to_s.split.each { |abbr| scores[person]['bad'][abbr] += 1 } if bad.present?
      end

      scores
    end

    # Placement counts and points for each instructor, keyed by person.
    def instructor_placements(people)
      scores = {}

      instructor_results.each do |(score, category, instructor), count|
        person = people[instructor]
        next unless person

        placement = @tabulator.tabulate(score, category)
        next unless placement

        results = (scores[person] ||= @tabulator.empty_counts.merge('points' => 0))
        results[placement[:category]][placement[:index]] += count if placement[:index]
        results['points'] += count * placement[:points]
      end

      scores
    end

    # Pairs of [[value, heat category, instructor id], count], carrying the same
    # category that student_results does and for the same reason.
    def instructor_results
      Score.joins(heat: {entry: [:follow]}).
        group(:value, 'heat.category', :follow_id).
        where(follow: {type: 'Professional'}).
        count(:value).to_a +
      Score.joins(heat: {entry: [:lead]}).
        group(:value, 'heat.category', :lead_id).
        where(lead: {type: 'Professional'}).
        count(:value).to_a +
      Score.joins(heat: :entry).
        group(:value, 'heat.category', :instructor_id).
        where.not(entry: {instructor_id: nil}).
        count(:value).to_a +
      # Instructors credited by appearing in a solo formation.  Solos are scored
      # on a 0-100 scale the standings columns cannot represent, so
      # ScoreTabulator leaves these out of the placement totals.
      Score.joins(heat: {solo: :formations}).
        group(:value, 'heat.category', 'formations.person_id').
        count(:value).to_a
    end

    def instructor_feedback_results
      Score.joins(heat: {entry: [:follow]}).
        where(follow: {type: 'Professional'}).
        pluck(:follow_id, :good, :bad).map { |id, g, b| [id, g, b] } +
      Score.joins(heat: {entry: [:lead]}).
        where(lead: {type: 'Professional'}).
        pluck(:lead_id, :good, :bad).map { |id, g, b| [id, g, b] } +
      Score.joins(heat: :entry).
        where.not(entry: {instructor_id: nil}).
        pluck(:instructor_id, :good, :bad).map { |id, g, b| [id, g, b] }
    end

    # Common setup for score view methods
    def setup_score_view_params
      @details = params[:details] == true || params[:details] == "true"
      event = Event.current
      @column_order = event.column_order
      @last_score_update = Score.maximum(:updated_at)
    end

    # Common POST request handling for score views
    def handle_post_request(partial_name)
      if request.post?
        render turbo_stream: turbo_stream.replace("#{partial_name}-scores",
          render_to_string(partial: partial_name, layout: false)
        )
      end
    end

    # Process callback data for a single dance
    def process_dance_for_callbacks(dance, dances)
      # Check if there are any scores for this dance
      total_scores = dance.heats.joins(:scores).count
      
      return unless total_scores > 0
      
      heat_numbers = dance.heats.where(number: 1..).distinct.pluck(:number)

      # Splitting a competition gives each part the same name
      namesakes = dances.select {|other| other != dance && other.name == dance.name && @scored_heats[other.id]}
      
      heat_numbers.each do |heat_number|
        process_heat_for_callbacks(dance, heat_number, heat_numbers, namesakes)
      end
    end

    # Process callback data for a single heat within a dance
    def process_heat_for_callbacks(dance, heat_number, heat_numbers, namesakes)
      heading = dance.name
      heading += " - Heat #{heat_number.to_i == heat_number ? heat_number.to_i : heat_number}" if heat_numbers.length > 1 || namesakes.any?
      if namesakes.any? {|other| @scored_heats[other.id].include? heat_number}
        part = MultiLevel.find_by(dance: dance)&.name
        heading += " (#{part})" if part
      end

      # Create a unique key for each dance/heat combination
      dance_heat_key = [dance.id, heat_number]
      @scores[dance_heat_key] = { heading: heading, dance: dance, heat_number: heat_number, entries: {} }
      
      heats = dance.heats.where(number: heat_number)
      scores = Score.joins(:heat).where(heat: heats).where.not(value: [nil, '']).includes(:judge, heat: :entry)
      
      return unless scores.any?
      
      # Group scores by slot to understand semi-finals vs finals
      scores_by_slot = scores.group_by(&:slot)
      valid_slots = scores_by_slot.keys.compact
      final_slot = valid_slots.max
      semi_final_slots = valid_slots.select { |slot| slot && final_slot && slot < final_slot }
      
      return unless semi_final_slots.any?
      
      # Get entries that were called back to finals
      called_back_entries = determine_called_back_entries(heat_number, heats, final_slot, semi_final_slots)
      
      # Process callback votes and create entry data
      process_callback_votes(dance_heat_key, scores_by_slot, semi_final_slots, called_back_entries)
    end

    # Determine which entries were called back to finals
    def determine_called_back_entries(heat_number, heats, final_slot, semi_final_slots)
      called_back_entries = Set.new
      if final_slot && semi_final_slots.any?
        called_back_entry_ids = determine_callbacks(heat_number, heats, semi_final_slots)
        called_back_entries = Set.new(Entry.where(id: called_back_entry_ids))
      end
      called_back_entries
    end

    # Process callback votes for semi-finals and create entry data
    def process_callback_votes(dance_heat_key, scores_by_slot, semi_final_slots, called_back_entries)
      entry_callbacks = {}
      entry_judges = {}
      
      semi_final_slots.each do |slot|
        slot_scores = scores_by_slot[slot]
        
        slot_scores.each do |score|
          entry = score.heat.entry
          entry_callbacks[entry] ||= 0
          entry_callbacks[entry] += 1 if score.value.to_i >= 1
          
          if score.value.to_i >= 1
            entry_judges[entry] ||= Set.new
            entry_judges[entry].add(score.judge)
          end
        end
      end
      
      # Create entries in the format expected by multis view
      entry_callbacks.each do |entry, votes|
        @scores[dance_heat_key][:entries][entry] = {
          'callbacks' => votes,
          'called_back' => called_back_entries.include?(entry),
          'judges' => entry_judges[entry] || Set.new
        }
      end
    end

    # Shared method to determine which entries were called back to finals
    def determine_callbacks(heat_number, heats_or_subjects, semi_final_slots)
      # Convert to array of Heat objects if needed
      subjects = heats_or_subjects.respond_to?(:includes) ? 
                   heats_or_subjects.includes(entry: [:lead, :follow]).to_a : 
                   heats_or_subjects
      
      if subjects.length <= 8
        # For heats with 8 or fewer couples, no semi-final round is required
        # All couples proceed directly to finals
        subjects.map(&:entry_id)
      else
        # Use the callback ranking logic for large heats
        ranks = Heat.rank_callbacks(heat_number, semi_final_slots)
          .map {|entry, rank| [entry.id, rank]}.group_by {|id, rank| rank}
        
        called_back = []
        ranks.each do |rank, entries|
          break if called_back.length + entries.length > 8
          called_back.concat(entries.map(&:first))
        end
        called_back
      end
    end

    def final_scores
      # For multi-dance events, use parent dance's heat_length
      parent_dance = @heat.dance.multi_dances.first&.parent || @heat.dance
      heat_length = parent_dance.heat_length

      # Check if this is a packed multi-dance heat (multiple dance_ids in same heat number)
      # Must check BEFORE callback filtering since packed splits need per-split handling
      dance_ids = @subjects.map(&:dance_id).uniq
      @packed_splits = dance_ids.length > 1 && @subjects.first&.category == 'Multi'

      if @packed_splits
        # For packed splits, check if each split has ≤8 entries (direct to finals)
        splits = @subjects.group_by(&:dance_id)
        max_split_size = splits.values.map(&:length).max

        if max_split_size <= 8
          # All splits have ≤8 entries - skip callback filtering, go directly to finals
          # No semi-finals were needed, so no callbacks exist
        else
          # Some splits have >8 - apply callback filtering per-split
          splits.each do |dance_id, split_subjects|
            if split_subjects.length > 8
              called_back = determine_callbacks(@number, split_subjects, ..heat_length)
              @subjects.select! do |heat|
                heat.dance_id != dance_id || called_back.include?(heat.entry_id)
              end
            end
          end
        end

        # For packed heats, score each split separately
        final_scores_by_split
      else
        # select callbacks for finals using shared logic
        called_back = determine_callbacks(@number, @subjects, ..heat_length)
        @subjects.select! {|heat| called_back.include? heat.entry_id}

        # Original logic for non-packed heats
        final_scores_single
      end
    end

    def final_scores_single
      # find scores for finals, or create them in random order if they don't exist
      scores = Score.joins(:heat)
        .where(judge: @judge, heats: {number: @number}, slot: @slot)

      remove = scores.select {|score| !@subjects.any? {|heat| heat.entry_id == score.heat.entry_id}}
      remove.each {|score| score.destroy}
      scores -= remove

      scores.select! {|score| score.value.to_i <= @subjects.length}
      pending = @subjects.select {|heat| !scores.any? {|score| score.heat.entry_id == heat.entry_id}}.shuffle
      ranks = (1..@subjects.length).to_a - scores.map(&:value).map(&:to_i)

      pending.zip(ranks).each do |heat, rank|
        score = Score.find_or_create_by(judge: @judge, heat: heat, slot: @slot)
        score.value = rank.to_s
        score.save
        scores << score
      end

      scores.to_a.sort_by {|score| score.value.to_i}
    end

    def final_scores_by_split
      # Group subjects by dance_id (each dance_id is a separate split/competition)
      @splits = @subjects.group_by(&:dance_id)

      # Get MultiLevel names for each split
      @split_names = {}
      @splits.keys.each do |dance_id|
        ml = MultiLevel.find_by(dance_id: dance_id)
        @split_names[dance_id] = ml&.name || Dance.find(dance_id).name
      end

      # Sort splits by dance order (negative orders come after positive)
      @splits = @splits.sort_by { |dance_id, _| Dance.find(dance_id).order }.to_h

      all_scores = []

      @splits.each do |dance_id, split_subjects|
        # find scores for this split
        split_heat_ids = split_subjects.map(&:id)
        scores = Score.where(judge: @judge, heat_id: split_heat_ids, slot: @slot)

        # remove scores for subjects no longer in this split
        remove = scores.select { |score| !split_heat_ids.include?(score.heat_id) }
        remove.each(&:destroy)
        scores = scores.to_a - remove

        # filter out invalid ranks
        scores.select! { |score| score.value.to_i <= split_subjects.length }

        # assign ranks to pending subjects
        pending = split_subjects.select { |heat| !scores.any? { |score| score.heat_id == heat.id } }.shuffle
        existing_ranks = scores.map { |s| s.value.to_i }
        ranks = (1..split_subjects.length).to_a - existing_ranks

        pending.zip(ranks).each do |heat, rank|
          score = Score.find_or_create_by(judge: @judge, heat: heat, slot: @slot)
          score.value = rank.to_s
          score.save
          scores << score
        end

        all_scores.concat(scores.sort_by { |score| score.value.to_i })
      end

      all_scores
    end

    # Sort and group subjects by ballroom
    # Returns [ballrooms_count, ballrooms_hash]
    def sort_and_group_subjects(subjects, judge, event, number, sort_order, show, is_final)
      # For finals, preserve the rank order from final_scores (don't re-sort)
      unless is_final
        # Apply assignment sorting first, before ballroom assignment
        if show != 'mixed'
          subjects.sort_by! do |subject|
            assignment_priority = subject.scores.any? {|score| score.judge_id == judge.id} ? 0 : 1
            [assignment_priority, subject.dance_id, subject.entry.lead.back || 0]
          end
        else
          subjects.sort_by! {|heat| [heat.dance_id, heat.entry.lead.back || 0]}
        end
      end

      ballrooms_count = subjects.first&.dance_category&.ballrooms || event.ballrooms

      # For rotating ballrooms (3+ physical ballrooms), if heats don't have persisted
      # ballrooms, we need to generate the full agenda to get correct assignments
      uses_rotating = ballrooms_count >= 3
      needs_full_agenda = uses_rotating && subjects.any? { |h| h.ballroom.blank? }

      if needs_full_agenda
        # Generate full agenda to compute ballrooms with proper state tracking
        generate_agenda unless @agenda
        ballrooms = lookup_ballrooms_from_agenda(subjects)
      else
        ballrooms = assign_rooms(ballrooms_count, subjects, number, preserve_order: show != 'mixed')
      end

      if sort_order == 'level'
        ballrooms.each do |ballroom, ballroom_subjects|
          ballroom_subjects.sort_by! do |subject|
            entry = subject.entry
            assignment_priority = show != 'mixed' && subject.scores.any? {|score| score.judge_id == judge.id} ? 0 : 1
            [assignment_priority, entry.level_id || 0, entry.age_id || 0, entry.lead.back || 0]
          end
        end
      end

      [ballrooms_count, ballrooms]
    end

    # Look up ballroom assignments from pre-generated agenda
    def lookup_ballrooms_from_agenda(subjects)
      subject_ids = subjects.map(&:id).to_set
      matched_ids = Set.new
      result = Hash.new { |h, k| h[k] = [] }

      @agenda.each do |_category, heats_by_number|
        heats_by_number.each do |_number, rooms|
          next unless rooms.is_a?(Hash)

          rooms.each do |ballroom, heats|
            heats.each do |heat|
              if subject_ids.include?(heat.id) && !matched_ids.include?(heat.id)
                matched_ids.add(heat.id)
                # Category scoring lists a couple once for each student
                result[ballroom].concat(subjects.select { |s| s.id == heat.id })
              end
            end
          end
        end
      end

      # Sort by ballroom letter (nil sorts first)
      result.sort_by { |k, _| k.to_s }.to_h
    end

    # Validate feedback configuration for duplicate/empty abbreviations
    def validate_feedbacks(feedbacks)
      errors = []
      abbrs = {}

      feedbacks.each do |feedback|
        if feedback.abbr.blank?
          errors << "Feedback \"#{feedback.value}\" has an empty abbreviation"
        elsif abbrs[feedback.abbr]
          errors << "Duplicate abbreviation \"#{feedback.abbr}\" used by both \"#{abbrs[feedback.abbr]}\" and \"#{feedback.value}\""
        else
          abbrs[feedback.abbr] = feedback.value
        end
      end

      errors
    end
end
