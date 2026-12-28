class HeatsController < ApplicationController
  include HeatScheduler
  include EntryForm
  include Printable
  include Retriable
  include DanceLimitCalculator

  skip_before_action :authenticate_user, only: %i[ mobile ]
  before_action :set_heat, only: %i[ show edit update destroy ]

  permit_site_owners :show, trust_level: 25
  permit_site_owners :edit, :update, :destroy, trust_level: 50

  # GET /heats or /heats.json
  def index
    # Override to always show times in admin view (unless already set by caller)
    @include_times = true if @include_times.nil?
    generate_agenda

    # Build ballroom lookup from agenda for views
    @ballroom_lookup = {}
    @agenda.each do |_category, heats_by_number|
      heats_by_number.each do |_number, rooms|
        next unless rooms.is_a?(Hash)
        rooms.each do |ballroom, heats|
          heats.each { |heat| @ballroom_lookup[heat.id] = ballroom }
        end
      end
    end

    @solos = Solo.includes(:heat).order('heats.number').
      map {|solo| solo.heat.number}

    @stats = @heats.group_by {|number, heats| heats.length}.
      map {|size, entries| [size, entries.map(&:first)]}.
      sort

    @ballrooms = Event.current.ballrooms
    choose_columns

    @undoable = !@locked && undoable
    @renumber = !@locked && renumber_needed
    @has_scratched = !@locked && Heat.where(number: ...0).any?

    # detect if categories were reordered
    first_heats = @agenda.map {|category| category.last.first}.compact.map(&:first)
    @renumber ||= (first_heats != first_heats.sort)

    @issues = @heats.map {|number, heats|
      [number, heats.map {|heat|
        e=heat.entry
        # Collect participants, excluding Nobody (id=0) to allow partnerless entries
        participants = []
        participants << e.lead_id if heat.number > 0 && e.lead_id != 0
        participants << e.follow_id if heat.number > 0 && e.follow_id != 0
        participants
      }.flatten.tally.select {|person, count| number > 0 && count > 1}
      ]
    }.select {|number, issues| !issues.empty?}

    limited_availability = Person.where.not(available: nil).all
    if @start && limited_availability.any?
      start_times = @heats.map {|heat| [heat.first.to_f, @start[heat.first]]}

      limited_availability.each do |person|
        ok = person.eligible_heats(start_times)

        heats = Heat.joins(:entry).
          includes(:dance, entry: [:lead, :follow]).
          where(entry: {lead: person}).
          or(Heat.where(entry: {follow: person})).
          or(Heat.where(id: Formation.joins(:solo).where(person: person, on_floor: true).pluck(:heat_id)))

        heats.each do |heat|
          if !ok.include?(heat.number.to_f) && heat.number > 0
            @issues << [heat.number, [[person.id, 0]]]
          end
        end
      end
    end

    @categories = (Category.all + CatExtension.all).map {|cat| [cat.name, cat]}.to_h

    # Handle category filtering for pagination
    @selected_category = params[:cat]
    if params[:heat]
      number = params[:heat].to_f.abs
      key = @agenda.keys.find {|name| @agenda[name].any? {|heat, _rooms| heat == number}}
      @selected_category = helpers.section_slug(key) if key
    end
    if @selected_category
      key = @agenda.keys.find { |k| helpers.section_slug(k) == @selected_category }
      @filtered_agenda = @agenda.slice(key) if key
    end
  end

  def mobile
    index
    @event = Event.current
    @layout = 'mx-0'
    @nologo = true
    @search = params[:q] || params[:search]
    @combine_open_and_closed = @event.heat_range_cat == 1
  end

  def djlist
    @heats = Heat.all.where(number: 1..).order(:number).group(:number).includes(:dance)

    @agenda = @heats.group_by(&:dance_category).map do |category, heats|
      [heats.map {|heat| heat.number}.min, category&.name]
    end.to_h

    @layout = ''
    @nologo = true
    @font_size = Event.current.font_size

    @combine_open_and_closed = Event.current.heat_range_cat == 1

    respond_to do |format|
      format.html
      format.pdf do
        render_as_pdf basename: "djlist"
      end
    end
  end

  # GET /heats/book or /heats/book.json
  def book
    @type = params[:type]
    @event = Event.current
    @ballrooms = Event.current.ballrooms
    @include_times = @event.include_times
    index
    @font_family = @event.font_family
    @font_size = @event.font_size
    @layout = 'mx-auto w-full print:w-full'

    @assignments = {}
    if @event.assign_judges and @type == 'judge'
      @assignments = Score.joins(:judge).pluck(:heat_id, :name).
        map {|heat, judge| [heat, Person.display_name(judge)]}.to_h

      if params[:judge]
        @judge = Person.find(params[:judge])
      end

      @show_solos = params[:solos] || @judge&.judge&.review_solos&.downcase
    end

    respond_to do |format|
      format.html
      format.pdf do
        render_as_pdf basename: @type == 'judge' ? 'judge-heat-book' : "master-heat-book"
      end
    end
  end

  # GET /heats/1 or /heats/1.json
  def show
  end

  # GET /heats/knobs
  def knobs
    @categories = Person.distinct.pluck(:category).compact.length
    @levels = Person.distinct.pluck(:level).compact.length
  end

  # POST /heats/redo
  def redo
    return if refuse_when_locked(heats_url)

    schedule_heats
    notice = "#{Heat.maximum(:number).to_i} heats generated."

    unless Heat.where(number: 0.0).empty?
      locked = Category.where(locked: true).count
      notice += " #{locked} categories locked." if locked > 0
    end

    redirect_to heats_url, notice: notice
  end

  # POST /heats/undo
  def undo
    return if refuse_when_locked(heats_url)

    count = Heat.where('prev_number != number').update_all 'number = prev_number'

    # solos had the order that they have on the agenda then
    if count > 0
      Heat.where(category: 'Solo').includes(:dance, solo: :category_override, entry: [:lead, :follow]).
        map(&:base_dance_category).uniq.each {|category| order_solos(category)}
    end

    restart_parts
    notice = "#{helpers.pluralize count, 'heat'} undone."
    redirect_to heats_url, notice: notice
  end

  # POST /heats/clean
  def clean
    return if refuse_when_locked(heats_url)

    # Remove all scratched heats (number < 0) and orphaned entries
    scratched_count = Heat.where(number: ...0).count
    Heat.where(number: ...0).each {|heat| heat.destroy}
    Entry.includes(:heats).where(heats: {id: nil}).each {|entry| entry.destroy}

    restart_parts

    redirect_to heats_url, notice: "#{helpers.pluralize scratched_count, 'scratched heat'} removed."
  end

  def renumber
    source = nil

    if params['before']
      before = params['before'].to_f
      after = params['after'].to_f
      heats = Heat.where(number: before)
      source = heats.first || Heat.find_by(number: -before)

      if source && before > 0 && after > 0
        # get a list of all affected heats, including scratches
        heats = Heat.where(number: [
          Range.new(*[before, after].sort),
          Range.new(*[-before , -after].sort)
        ])

        # find unique heat numbers
        numbers = heats.map(&:number).map(&:abs).sort.uniq

        if numbers.include? after
          # heat number in use: rotate
          mappings = before < after ?
            numbers.zip(numbers.rotate(-1)) :
            numbers.zip(numbers.rotate)
        else
          # heat number not in use: take it
          mappings = [[before == before.to_i ? before.to_i : before, after]]
        end

        # convert to hash, including scratches
        mappings += mappings.map {|a, b| [-a, -b]}
        mappings = mappings.to_h

        # preload associations to avoid N+1 queries
        heats = heats.includes(solo: [], entry: [:lead, :follow])

        # apply mapping using bulk updates
        Heat.transaction do
          # collect heat updates
          heat_updates = {}

          heats.each do |heat|
            if mappings[heat.number]
              heat_updates[heat.id] = mappings[heat.number]
            end
          end

          # bulk update heats
          heat_updates.each do |id, new_number|
            Heat.where(id: id).update_all(number: new_number, updated_at: Time.current)
          end

          # the order of the solos in these categories follows the agenda
          heats.select(&:solo).map(&:base_dance_category).uniq.each {|category| order_solos(category)}
        end

        # (Updating them all at once doesn't tell the counter.)
        source&.broadcast_counter_update_if_locked
      end

    else
      return if refuse_when_locked(heats_url)

      # remove all scratches and orphaned entries
      Heat.where(number: ...0).each {|heat| heat.destroy}
      Entry.includes(:heats).where(heats: {id: nil}).each {|entry| entry.destroy}

      generate_agenda(by_level: false)
      unique_heat_numbers = @agenda.map {|category, heats| heats.map {|heat| heat.first.to_f}}.
        flatten.select {|number| number > 0}.uniq.sort
      newnumbers = unique_heat_numbers.zip(1..).to_h
      count = newnumbers.select {|n, i| n.to_f != i.to_f}.length

      Heat.transaction do
        Heat.all.each do |heat|
          number = heat.number.to_f.abs
          if heat.number != newnumbers[number]
            if heat.number >= 0
              heat.number = newnumbers[number] || 0
            else
              heat.number = -newnumbers[number] || 0
            end

            if heat.number < 0
              heat.destroy
            else
              heat.save! validate: false
            end
          end
        end
      end
    end

    restart_parts

    if params['before']
      show_moved source
    else
      redirect_to heats_url, notice: "#{count} heats renumbered."
    end
  end

  def merge
    before = params['before'].to_f
    after = params['after'].to_f
    moved = nil

    Heat.transaction do
      Heat.where(number: before).each do |heat|
        heat.number = after
        heat.save! validate: false
        moved = heat
      end
    end

    restart_parts

    show_moved moved
  end

  def drop
    if params[:source].start_with? '-'
      params[:before] = params[:source][1..]

      if params[:target].start_with? '-'
        params[:after] = params[:target][1..]
      else
        params[:after] = Heat.find(params[:target]).number
      end

      if params[:shift]
        return merge
      end
        return renumber
    end

    source = Heat.find(params[:source])

    if params[:target].start_with? '-'
      source.number = params[:target][1..].to_f
    else
      source.number = Heat.find(params[:target]).number
    end

    source.save! validate: false
    restart_parts

    show_moved source
  end

  # GET /heats/new
  def new
    @heat ||= Heat.new
    form_init(params[:primary])
    @dances = Dance.by_name.pluck(:name, :id).to_h
  end

  # GET /heats/1/edit
  def edit
    form_init(params[:primary], @heat.entry)

    @partner = @heat.entry.partner(@person).id
    @age = @heat.entry.age_id
    @level = @heat.entry.level_id
    @instructor = @heat.entry.instructor_id
    @ballroom = Event.exists?(ballrooms: 2..) || Category.exists?(ballrooms: 2..)
    @locked = Event.current.locked

    if Event.current.agenda_based_entries?
      dances = Dance.where(order: 0...).by_name

      if !dances.include?(@heat.dance) || !@heat.dance.freestyle_category
        @categories = dance_categories(@heat.dance, false)
        @category = @heat.dance.id
        # As it is for now, rather than the first that there is
        if @categories.length > 1 && @categories.none? {|_name, id| id == @category}
          @categories.unshift [@heat.base_dance_category&.name || 'None', @category]
        end
      end

      @dances = keep_dance(dances.map {|dance| [dance.name, dance.id]}, @heat.dance)
    else
      @dances = Dance.by_name.all.pluck(:name, :id)
    end

    @entry = @heat.entry
    keep_choices(@entry, @entry.partner(@person))

    if Event.current.assign_judges?
      scores = @heat.scores.where(value: nil, good: nil, bad: nil)

      if scores.length == 1
        judge = scores.first.judge
        @judge_id = judge.id
        # Those who are there, as when judges are assigned, and the one it has now
        @judges = Person.where(type: 'Judge').where.not(id: Judge.where(present: false).select(:person_id)).
          or(Person.where(id: judge.id)).by_name.map {|person| [person.display_name, person.id]}
      end
    end
  end

  # POST /heats or /heats.json
  def create
    @heat = Heat.new(heat_params)
    @heat.entry = find_or_create_entry(params[:heat])
    @heat.number ||= 0

    respond_to do |format|
      if @heat.save
        format.html { redirect_to heat_url(@heat), notice: "Heat was successfully created." }
        format.json { render :show, status: :created, location: @heat }
      else
        new
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @heat.errors, status: :unprocessable_content }
      end
    end
  end

  # PATCH/PUT /heats/1 or /heats/1.json
  def update
    entry = @heat.entry
    params[:heat][:ballroom] = nil if params[:heat][:ballroom] == ''
    # An event that doesn't track ages has no age in the form: keep the entry's
    params[:heat][:age] ||= entry.age_id
    replace = find_or_create_entry(params[:heat])

    # The same two people are billed as they were
    if replace.new_record? && [replace.lead, replace.follow] == [entry.lead, entry.follow]
      replace.studio = entry.studio
    end

    @heat.entry = replace

    # Without a number it would be nowhere on the agenda
    params[:heat][:number] = 0 if params[:heat][:number].to_s.blank? && params[:heat].key?(:number)

    # Another dance is another heat, which has no place yet
    moved = @heat.dance_id != params[:heat][:dance_id].to_i || @heat.category != params[:heat][:category]

    # Reassign to correct split dance for multi-dances based on entry's level and couple type
    dance = Dance.find_by(id: params[:heat][:dance_id]) || @heat.dance
    if dance.multi_children.any?
      all_dances = Dance.where(name: dance.name)
      multi_levels = MultiLevel.where(dance: all_dances).to_a
      if multi_levels.any?
        multi_level = multi_levels.find { |ml| entry_matches_multi_level?(replace, ml) }
        if multi_level
          @heat.dance_id = multi_level.dance_id
          params[:heat][:dance_id] = multi_level.dance_id
        end
      end
    end

    if Event.current.agenda_based_entries? and params[:heat][:number].to_i != 0
      category = Heat.find_by(number: params[:heat][:number].to_f)&.base_dance_category
      if category&.routines == true
        dance = Dance.find(params[:heat][:dance_id])
        dance = [dance, *Dance.where(name: dance.name)].find do |dance|
          Heat.new(entry: replace, dance: dance, category: params[:heat][:category]).base_dance_category == category
        end
        params[:heat][:dance_id] = dance.id if dance
      end
    end

    if moved
      params[:heat][:number] = 0
      dance_limit = Event.current.dance_limit
      if dance_limit
        @heat.dance_id = params[:heat][:dance_id].to_i
        @heat.category = params[:heat][:category]
        count = 0

        dance = Dance.find(@heat.dance_id)
        # Override limit to 1 for semi_finals dances
        effective_limit = dance&.semi_finals ? 1 : (dance&.limit || dance_limit)

        entry = @heat.entry
        combine_open_closed = Event.current.heat_range_cat == 1

        if combine_open_closed && %w(Open Closed).include?(@heat.category)
          # When combining open/closed, count both categories together
          entries = Entry.where(lead_id: entry.follow_id).or(Entry.where(follow_id: entry.follow_id)).pluck(:id)
          count = Heat.where(entry_id: entries, dance_id: @heat.dance_id, category: %w(Open Closed)).count

          entries = Entry.where(lead_id: entry.lead_id).or(Entry.where(follow_id: entry.lead_id)).pluck(:id)
          count = [count, Heat.where(entry_id: entries, dance_id: @heat.dance_id, category: %w(Open Closed)).count].max
        else
          # Original logic for separate counting
          entries = Entry.where(lead_id: entry.follow_id).or(Entry.where(follow_id: entry.follow_id)).pluck(:id)
          count = Heat.where(entry_id: entries, dance_id: @heat.dance_id, category: @heat.category).count

          entries = Entry.where(lead_id: entry.lead_id).or(Entry.where(follow_id: entry.lead_id)).pluck(:id)
          count = [count, Heat.where(entry_id: entries, dance_id: @heat.dance_id, category: @heat.category).count].max
        end

        if count >= effective_limit
          limit_text = dance&.semi_finals ? "1 (scrutineering)" : effective_limit.to_s
          category_text = combine_open_closed && %w(Open Closed).include?(@heat.category) ? "Open/Closed" : @heat.category
          @heat.errors.add(:dance_id, "limit of #{limit_text} reached for #{category_text}.")
        end
      end
    end

    respond_to do |format|
      if not @heat.errors.any? and @heat.update(heat_params)

        if params[:judge_id]
          scores = @heat.scores.where(value: nil, good: nil, bad: nil)
          if scores.length == 1
            scores.first.update!(judge_id: params[:judge_id])
          end
        end

        format.html { redirect_to params['return-to'] || person_path(@person),
          notice: "Heat was successfully updated." }
        format.json { render :show, status: :ok, location: @heat }
      else
        edit
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @heat.errors, status: :unprocessable_content }
      end
    end

    if replace != entry
      entry.reload
      entry.destroy if entry.heats.empty?
    end

    assign_unassigned_to_judges
  end

  # DELETE /heats/1 or /heats/1.json
  def destroy
    if @heat.number != 0
      notice = "Heat was successfully #{@heat.number < 0 ? 'restored' : 'scratched'}."
      @heat.number = -@heat.number
      @heat.save! validate: false
    elsif @heat.entry.heats.length == 1
      @heat.entry.destroy
      notice = "Heat was successfully removed."
    else
      @heat.destroy
      notice = "Heat was successfully removed."
    end

    respond_to do |format|
      redirect_url = params['return-to'] || (params[:primary] ? person_url(params[:primary]) : heats_url)
      format.html { redirect_to redirect_url, status: 303, notice: notice }
      format.json { head :no_content }
    end
  end

  # attempt to schedule unscheduled heats when locked
  def schedule_unscheduled
    event = Event.current
    unscheduled = Heat.includes(entry: [:lead, :follow]).where(number: 0).order(:id)

    # find people with time restrictions
    people = unscheduled.map {|heat| [heat.entry.lead_id, heat.entry.follow_id]}.flatten.uniq
    limited_availability = Person.where(id: people).where.not(available: nil)
    time_restrictions = {}
    if people.any?
      @include_times = true
      generate_agenda
      start_times = @heats.map {|heat| [heat.first.to_f, @start && @start[heat.first]]}

      limited_availability.each do |person|
        time_restrictions[person.id] = person.eligible_heats(start_times)
      end
    end

    scheduled = {true => 0, false => 0}

    scored = Score.includes(:heat).where.not(value: nil, good: nil, bad: nil).distinct.pluck(:number)

    unscheduled.each do |heat|
      avail = Heat.joins(:entry).where(dance_id: heat.dance_id, category: heat.category).group('number').
        where.not(number: ..0).where.not(number: scored).
        pluck('number, AVG(entries.level_id) as avg_level, COUNT(heats.id) as count').
        sort_by {|number, level, count| [(level - heat.entry.level_id).abs, number]}

      # A solo has the floor to itself, so there's no heat to add it to
      avail = [] if heat.category == 'Solo'

      avail.each do |number, level, count|
        next if time_restrictions[heat.entry.lead_id] && !time_restrictions[heat.entry.lead_id].include?(number.to_f)
        next if time_restrictions[heat.entry.follow_id] && !time_restrictions[heat.entry.follow_id].include?(number.to_f)

        # Nobody (id=0) can be the partner of several, and whoever avoids someone isn't there with them
        on_floor = Entry.joins(:heats).where(heats: {number: [-number, number]}).pluck(:lead_id, :follow_id).flatten - [0]
        couple = [heat.entry.lead, heat.entry.follow]
        next if couple.any? {|person| on_floor.include?(person.id) || on_floor.include?(person.exclude_id)}
        next if Person.where(id: on_floor, exclude_id: couple.map(&:id)).any?

        category = heat.dance_category
        next if count >= (category&.max_heat_size || event.max_heat_size || 9999)

        ballrooms = category&.ballrooms || event.ballrooms
        if ballrooms == 2
          if heat.entry.lead.type == 'Student'
            heat.ballroom = 'B'
          else
            heat.ballroom = 'A'
          end
        end

        heat.number = number
        heat.save! validate: false
        break
      end

      scheduled[heat.number != 0.0] += 1
    end

    if scheduled[false] == 0
      notice = "#{scheduled[true]} heats scheduled"
    elsif scheduled[true] == 0
      notice = "no heats scheduled"
    else
      notice = "#{scheduled[true]} heats scheduled; #{scheduled[false]} heats not scheduled"
    end

    assign_unassigned_to_judges

    redirect_to heats_url, notice: notice
  end

  def reset_open
    count = Heat.where(category: 'Closed').update_all(category: 'Open')

    redirect_to settings_event_index_path(tab: 'Advanced'),
      notice: "#{helpers.pluralize(count, 'heat')} reset to open."
  end

  def reset_closed
    count = Heat.where(category: 'Open').update_all(category: 'Closed')

    redirect_to settings_event_index_path(tab: 'Advanced'),
      notice: "#{helpers.pluralize(count, 'heat')} reset to closed."
  end

  def limits
    @event = Event.current
    @overall_limit = @event.dance_limit

    # Get all violations using the centralized concern
    @violations = self.class.find_all_violations

    # Sort violations by excess (highest first), then by count, then by person name
    @violations.sort_by! { |v| [-v[:excess], -v[:count], v[:person], v[:dance]] }

    # Build dance limits list for display
    @dance_limits = Dance.all.order(:name).map do |dance|
      {
        name: dance.name,
        id: dance.id,
        limit: dance.limit,
        effective_limit: dance.effective_limit,
        is_custom: dance.limit.present?
      }
    end
  end

  private
    # Use callbacks to share common setup or constraints between actions.
    def set_heat
      @heat = Heat.find(params[:id])

      @studio = @heat&.subject&.studio
    end

    # Only allow a list of trusted parameters through.
    def heat_params
      params.require(:heat).permit(:number, :category, :dance_id, :ballroom)
    end

    # What to show about each couple
    def choose_columns
      event = Event.current
      @backnums = event.backnums
      @track_ages = event.track_ages
      @column_order = event.column_order
      @locked = event.locked?
      @combine_open_and_closed = event.heat_range_cat == 1

      if @backnums
        if Entry.includes(:heats).where.not(heats: {category: 'Solo'}).empty?
          if Person.where.not(back: nil).empty?
            @backnums = false
          end
        end
      end
    end

    # Send the section of the agenda that a heat was moved in, which is the one
    # that says so: the page has only that one.
    def show_moved(heat)
      respond_to do |format|
        format.turbo_stream {
          @include_times = true  # Override for admin view
          generate_agenda

          # Without it, or when it joined another, it's where the heat is now
          number = heat && Heat.find(heat.id).number.abs
          name = @agenda.keys.find {|key| "cat-#{helpers.section_slug(key)}" == params[:id]}
          name ||= @agenda.keys.find {|key| @agenda[key].any? {|heats| heats.first == number}}
          target = params[:id].presence || (name && "cat-#{helpers.section_slug(name)}")

          choose_columns
          @renumber = !@locked && renumber_needed
          @undoable = !@locked && undoable
          @has_scratched = !@locked && Heat.where(number: ...0).any?

          render turbo_stream: [
            if name
              turbo_stream.replace(target,
                render_to_string(partial: 'category', layout: false, locals: {cat: name, heats: @agenda[name]}))
            elsif target
              turbo_stream.remove(target)
            end,
            turbo_stream.replace("renumber", render_to_string(partial: 'renumber'))
          ].compact
        }

        format.html { redirect_to heats_url }
      end
    end

    # The later parts of categories start where the agenda has them now
    def restart_parts
      refresh_extension_starts if CatExtension.any?
    end

    # Order the solos of a category as they are on the agenda, which is the order
    # that Redo puts them in and that the solos page shows.
    def order_solos(category)
      solos = Heat.where(category: 'Solo').where.not(number: 0).
        includes(:dance, solo: :category_override, entry: [:lead, :follow]).
        select {|heat| heat.solo && heat.base_dance_category == category}.
        sort_by {|heat| [heat.number.abs, heat.solo.order, heat.id]}.map(&:solo)

      solos.zip(solos.map(&:order).sort).each do |solo, order|
        next if solo.order == order
        Solo.where(id: solo.id).update_all(order: order, updated_at: Time.current)
      end
    end

    # Find heats that are not assigned to a judge, and assign them
    def assign_unassigned_to_judges
      return unless Event.current.assign_judges?
      return unless Score.where(value: nil, good: nil, bad: nil, comments: nil).any?

      # find heats that have not been assigned to a judge, whether or not others at the same time have been
      heats = Heat.where(number: 0.1..).where.not(id: Score.where.not(heat_id: nil).select(:heat_id)).
        where.not(category: "Solo").order(:number, :id)

      return if heats.empty?

      # exclude judges that are not present
      exclude = Judge.where(present: false).pluck(:person_id)
      include = Person.where(type: 'Judge').where.not(id: exclude).all.shuffle.map {|judge| [judge.id, 0]}.to_h
      return if include.empty?

      retry_transaction do
        heats.each do |heat|
          # select judge with fewest couples in this heat
          judge_id = include.merge(Score.joins(:heat).where(judge_id: include.keys).
            where(heats: {number: heat.number.to_f}).group(:judge_id).count).
            invert.sort.first.last

          next unless judge_id
          Score.create! heat_id: heat.id, judge_id: judge_id
        end
      end
    end
end
