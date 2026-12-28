class EntriesController < ApplicationController
  before_action :set_entry, only: %i[ show edit update destroy ]
  include EntryForm
  include DanceLimitCalculator
  include MultiLevelSplitter

  permit_site_owners :new, :edit, :create, :update, :destroy, trust_level: 50

  # GET /entries or /entries.json
  def index
    @track_ages = Event.current.track_ages

    where = {}

    @dance = params[:dance]
    @dance_name = nil
    unless @dance.blank?
      dance = Dance.find_by(id: params[:dance])
      if dance
        @dance_name = dance.name
        dance_ids = Dance.where(name: dance.name).pluck(:id)
        where[:dance_id] = dance_ids
      else
        where[:dance_id] = params[:dance]
      end
    end

    @age = params[:age]
    where[:age] = {id: params[:age]} unless @age.blank?

    @level = params[:level]
    where[:level] = {id: params[:level]} unless @level.blank?

    plus = nil

    @couple = params[:couple]
    if @couple == 'Pro-Am'
      where[:lead] = {type: 'Professional'}
      where[:follow] = {type: 'Student'}
      plus = Heat.where(where.merge(lead: {type: 'Student'}, follow: {type: 'Professional'}))
    elsif @couple == 'Amateur Couple'
      where[:lead] = {type: 'Student'}
      where[:follow] = {type: 'Student'}
    elsif @couple == 'Professional'
      where[:lead] = {type: 'Professional'}
      where[:follow] = {type: 'Professional'}
    end

    @ages = Age.order(:id).pluck(:description, :id)
    @levels = Level.order(:id).pluck(:name, :id)
    @couple_types = ['Pro-Am', 'Amateur Couple', 'Professional']

    selected = Heat.where(where)
    selected = selected.or(plus) if plus
    selected = selected.includes(entry: [:lead, :follow, :level, :age], dance: [])

    # Check if this is a multi-dance to determine default sort
    # A dance is considered multi if it has multi_children OR has heat_length set
    is_multi_dance = false
    if @dance_name
      main_dance = Dance.find_by(id: params[:dance])
      is_multi_dance = main_dance&.multi_children&.any? || main_dance&.heat_length.to_i > 0
    end

    # Apply sorting based on the sort parameter
    # Default to 'level' sort for multi-dance views to match Competition Splits table
    sort_param = params[:sort]
    sort_param = 'level' if sort_param.blank? && is_multi_dance

    case sort_param
    when 'lead'
      selected = selected.joins(entry: :lead).order('people.name')
    when 'follow'
      selected = selected.joins(entry: :follow).order('people.name')
    when 'dance'
      selected = selected.joins(:dance).order('dances.name')
    when 'level'
      # Order by couple type, then level, then age (to match multi-level splits display)
      # MultiLevels are ordered by couple_type, start_level, start_age
      # Couple type order: Amateur Couple (Student+Student) before Pro-Am (has Professional)
      # Professional < Student alphabetically, so DESC puts Student first (Amateur Couple before Pro-Am)
      selected = selected.joins(entry: [:level, :age])
        .joins("INNER JOIN people AS leads ON leads.id = entries.lead_id")
        .joins("INNER JOIN people AS follows ON follows.id = entries.follow_id")
        .order('leads.type DESC, follows.type DESC, levels.id, ages.id')
    when 'age'
      selected = selected.joins(entry: :age).order('ages.id')
    end

    @heats = selected.all

    # Gather multi-level information if this is a multi-dance
    # (reuse is_multi_dance computed above for default sort)
    @is_multi = is_multi_dance

    if @is_multi
      # Get all dances with this name
      all_dances = Dance.where(name: @dance_name)

      # Get all multi_levels for these dances, ordered by couple_type then level then age
      @multi_levels = MultiLevel.where(dance: all_dances)
        .order(:couple_type, :start_level, :start_age).to_a

      # Get the range of levels and ages shown on this page
      if @heats.any?
        level_ids = @heats.map { |h| h.entry.level_id }.uniq.sort
        @min_level = level_ids.min
        @max_level = level_ids.max
        @level_ids = level_ids

        age_ids = @heats.map { |h| h.entry.age_id }.uniq.sort
        @min_age = age_ids.min
        @max_age = age_ids.max
        @age_ids = age_ids

        # Determine couple types present
        @couple_types_present = []
        @heats.each do |h|
          couple_type = determine_couple_type(h.entry)
          @couple_types_present << couple_type unless @couple_types_present.include?(couple_type)
        end
      else
        @level_ids = []
        @age_ids = []
        @couple_types_present = []
      end

      # Check if age or couple splits are active
      @has_age_splits = @multi_levels.any? { |ml| ml.start_age.present? }
      @has_couple_splits = @multi_levels.any? { |ml| ml.couple_type.present? }
    end
  end

  # GET /entries/1 or /entries/1.json
  def show
  end

  # GET /entries/new
  def new
    @entry ||= Entry.new
    setup_new_form
  end

  # GET /entries/1/edit
  def edit
    form_init(params[:primary], @entry)
    agenda_init

    partner = @entry.partner(@person)
    @partner = partner.id
    @age = @entry.age_id
    @level = @entry.level_id

    @next = params[:next]

    menus = @agenda.reject do |menu|
      (menu[:title] == 'CLOSED CATEGORY' && !@include_closed) || (menu[:title] == 'OPEN CATEGORY' && !@include_open)
    end
    shown = menus.group_by { |menu| menu[:category] }.
      transform_values { |menus| menus.flat_map { |menu| menu[:dances].map(&:id) } }
    tally_entry(shown)

    unless @avail.values.include? @partner
      partner = @entry.partner(@person)
      @avail[partner.display_name] = @partner
      if partner.type == 'Professional'
        @instructors[partner.display_name] = @partner
      end
    end

    # Offer what the entry has now, even if it no longer would be offered: the
    # browser would submit the first of a menu that doesn't have it
    instructor = @entry.instructor
    if instructor && !@instructors.values.include?(instructor.id)
      @instructors[instructor.display_name] = instructor.id
    end
    unless @levels.any? { |_name, id| id == @level }
      @levels << [@entry.level.name, @level]
    end

    if @entry.lead.type != 'Professional' or @entry.follow.type != 'Professional'
      @studios = [@person.studio, partner.studio, @entry.instructor&.studio].compact.uniq
      # Include entry's current studio if it doesn't match participant studios (allows fixing mismatches)
      if @entry.studio && !@studios.include?(@entry.studio)
        @studios << @entry.studio
      end
      @studio = @studios.find {|studio| studio.name == @entry.invoice_studio}&.id if @studios.length > 1
      @split = @entry.invoice_studio == 'Split'
    end
  end

  # POST /entries or /entries.json
  def create
    entry = params[:entry]

    @entry = find_or_create_entry(entry)

    Entry.transaction do
      update_heats(entry, new: true)
      raise ActiveRecord::Rollback if @entry.errors.any?
    end

    if @entry.errors.any?
      # A couple who have an entry already are shown that one
      entries = @entries
      @entry.persisted? ? setup_edit_form : setup_new_form
      @entries = entries
      return render :edit, status: :unprocessable_content
    end

    respond_to do |format|
      if @entry.save
        if Event.current.package_required
          @entry.lead.default_package!
          @entry.follow.default_package!
        end

        format.html { redirect_to @person, notice: "#{helpers.pluralize @total, 'heat'} successfully created." }
        format.json { render :show, status: :created, location: @entry }
      else
        setup_new_form
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @entry.errors, status: :unprocessable_content }
      end
    end
  end

  # PATCH/PUT /entries/1 or /entries/1.json
  def update
    entry = params[:entry]
    # An event that doesn't track ages has no age in the form: keep the entry's
    entry[:age] ||= @entry.age_id
    replace = find_or_create_entry(entry)

    # Store lead and follow for later use
    @person = Person.find(entry[:primary] || 0)
    partner = Person.find(entry[:partner] || 0)
    if @person.role == "Follower" || partner.role == 'Leader' || entry[:role] == 'Follower'
      lead = partner
      follow = @person
    else
      lead = @person
      follow = partner
    end

    event = Event.current
    params[:entry][:age_id] = 1 if !event.track_ages

    previous = @entry.heats.length

    begin
      Entry.transaction do
        update_heats(entry)

        if @entry.errors.any?
          raise ActiveRecord::Rollback
        end

        # Also validate the replacement entry if it's different
        if replace && replace != @entry && !replace.valid?
          # Copy validation errors from replace to @entry so they show in the form
          replace.errors.each do |error|
            @entry.errors.add(error.attribute, error.message)
          end
          raise ActiveRecord::Rollback
        end
      end
    rescue ActiveRecord::Rollback
      # Transaction rolled back, errors are preserved
    end

    if @entry.errors.any? || (replace && replace != @entry && !replace.valid?)
      # Need to set up the form variables without losing errors
      entries = @entries
      setup_edit_form

      # Restore the entries that were tallied during update_heats
      @entries = entries

      return render :edit, status: :unprocessable_content
    end

    if not replace
      @entry.lead = lead
      @entry.follow = follow
      @entry.age_id = entry[:age] if entry[:age]
      @entry.level_id = entry[:level]
    elsif replace != @entry
      @total = 0
      @entry.reload

      # Find all heat numbers anyone new to the entry is already scheduled for
      newcomers = [replace.lead_id, replace.follow_id] - [@entry.lead_id, @entry.follow_id, 0]
      busy_heat_numbers = Heat.where(number: 1..).
        joins(:entry).
        where(entry: { id: Entry.where(lead_id: newcomers).or(Entry.where(follow_id: newcomers)) }).
        pluck(:number).map(&:to_i).to_set

      # An entry without heats has nothing below to save it
      replace.save!

      # Solos move too: they would otherwise be destroyed with the entry
      @entry.heats.to_a.each do |heat|
        # Reset heat number if a newcomer already has a heat at this number
        if heat.number > 0 && busy_heat_numbers.include?(heat.number)
          heat.number = 0
        end
        heat.entry = replace
        heat.save!
        @total += 1
      end
      @entry.reload
      @entry.destroy!
      @entry = replace
    end

    respond_to do |format|
      @entry.reload
      operation = 'changed'
      if @total
        case @entry.heats.length - previous
        when @total
          operation = 'added'
        when -@total
          operation = 'removed'
        else
          operation = 'changed'
        end
      end

      # The studio that is billed anyway is not a choice of studio
      attributes = entry_params
      if @entry.studio_id.nil? && @entry.invoice_studios.keys.map { |studio| studio&.id.to_s } == [attributes[:studio_id].to_s]
        attributes = attributes.except(:studio_id)
      end

      if @entry.update(attributes)
        format.html { redirect_to entry[:next] || @person, notice: "#{helpers.pluralize @total, 'heat'} #{operation}." }
        format.json { render :show, status: :ok, location: @entry }
      else
        edit
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @entry.errors, status: :unprocessable_content }
      end
    end
  end

    # GET /entriese/couples or /entries.json
    def couples
      @entries = Entry.preload(:lead, :follow).joins(:lead, :follow).
        where(lead: {type: 'Student'}, follow: {type: 'Student'}).
        order('lead.name').all
    end

  # DELETE /entries/1 or /entries/1.json
  def destroy
    person = Person.find(params[:primary])

    heats = 0

    if @entry.heats.any? {|heat| heat.number < 0}
      @entry.heats.each do |heat|
        if heat.number < 0
          heat.update(number: -heat.number)
          heats += 1
        end
      end
      notice = "#{helpers.pluralize heats, 'heat'} restored."
    elsif @entry.heats.any? {|heat| heat.number > 0}
      @entry.heats.each do |heat|
        if heat.number > 0
          heat.update(number: -heat.number)
          heats += 1
        end
      end
      notice = "#{helpers.pluralize heats, 'heat'} scratched."
    else
      heats = @entry.heats.length
      @entry.destroy
      notice = "#{helpers.pluralize heats, 'heat'} successfully removed."
    end

    respond_to do |format|
      format.html { redirect_to person_path(person), status: 303, notice: notice }
      format.json { head :no_content }
    end
  end

  def reset_ages
    people_count = Person.where.not(age_id: 1).update_all(age_id: 1, updated_at: Time.current)

    entry_count = Entry.where.not(age_id: 1).update_all(age_id: 1, updated_at: Time.current)
    groups = Entry.all.group_by {|entry| [entry.level_id, entry.lead_id, entry.follow_id, entry.instructor_id]}
    groups.each do |group, entries|
      next if entries.length < 2
      entries[1..].each do |entry|
        entry.heats.update_all(entry_id: entries[0].id)
        entry.destroy!
      end
    end

    redirect_to settings_event_index_path(tab: 'Advanced'),
      notice: "#{helpers.pluralize people_count, 'person'} and #{helpers.pluralize entry_count, 'entry'} updated."
  end

  # POST /entries/split_multi
  def split_multi
    multi_level_id = params[:multi_level_id]
    dance_id = params[:dance_id].to_i
    new_name = params[:name]

    dance = Dance.find(params[:dance].to_i)
    notice = nil

    Dance.transaction(requires_new: true) do
      misplaced = misplaced_heats(dance.name)

      # Determine which type of split operation this is
      if params[:stop_level].present? && params[:stop_level].to_i > 0
        # Level split
        if multi_level_id.blank?
          perform_initial_split(dance_id, params[:stop_level].to_i)
        else
          perform_update_split(multi_level_id.to_i, params[:stop_level].to_i)
        end
      elsif params[:stop_age].present? && params[:stop_age].to_i > 0
        # Age split
        if multi_level_id.blank?
          # Initial age split (no multi_levels exist yet)
          perform_initial_age_split(dance_id, params[:stop_age].to_i)
        else
          perform_age_split(multi_level_id.to_i, params[:stop_age].to_i)
        end
      elsif params[:couple_split].present?
        # Couple type split
        if multi_level_id.blank?
          # Initial couple split (no multi_levels exist yet)
          perform_initial_couple_split(dance_id, params[:couple_split])
        else
          perform_couple_split(multi_level_id.to_i, params[:couple_split])
        end
      elsif params.key?(:couple_split) && params[:couple_split].blank? && multi_level_id.present?
        # Couple type collapse - user selected "All" for a multi_level with couple_type
        perform_couple_collapse(multi_level_id.to_i)
      elsif new_name.present? && multi_level_id.present?
        # Just updating the name
        multi_level = MultiLevel.find(multi_level_id.to_i)
        multi_level.update!(name: new_name)
      end

      # Reassign all heats to their correct split dances based on current MultiLevel configuration
      reassign_heats_to_splits(dance.name)

      # Every couple competes in one split
      misplaced = misplaced_heats(dance.name) - misplaced
      if misplaced.any?
        couples = helpers.pluralize(misplaced.map(&:entry_id).uniq.length, 'couple')
        notice = "Nothing was changed: that would leave #{couples} in no split, or in more than one."
        raise ActiveRecord::Rollback
      end
    end

    # Redirect back to the entries page with the same query params
    redirect_to dance_entries_path(params[:dance]), notice: notice
  end

  # POST /entries/reset_splits
  def reset_splits
    dance_id = params[:dance].to_i
    dance = Dance.find(dance_id)

    # Find the original dance (positive order) and all split dances
    all_dances = Dance.where(name: dance.name)
    original_dance = all_dances.find_by(order: 0..) || dance

    # Move all heats to the original dance
    all_dances.each do |d|
      Heat.where(dance: d).update_all(dance_id: original_dance.id)
    end

    # Delete all multi_levels for this dance
    MultiLevel.where(dance: all_dances).destroy_all

    # Delete all split dances (negative order)
    all_dances.where(order: ...0).destroy_all

    redirect_to dance_entries_path(original_dance.id)
  end

  private
    # Use callbacks to share common setup or constraints between actions.
    def set_entry
      @entry = Entry.find(params[:id])
      @studio = @entry.subject.studio
    end

    # Only allow a list of trusted parameters through.
    def entry_params
      params.require(:entry).permit(:count, :dance_id, :lead_id, :follow_id, :studio_id)
    end

    def setup_edit_form
      form_init(params[:entry][:primary], @entry)
      agenda_init

      @partner = @entry.partner(@person).id
      @age = @entry.age_id
      @level = @entry.level_id
      @next = params[:next]
    end

    def setup_new_form
      form_init(params[:primary])
      agenda_init

      # Auto-select Nobody if partnerless entries are enabled and student
      if Event.current.partnerless_entries && @person&.type == 'Student' && Person.exists?(0)
        @partner = 0
      else
        @partner = nil
      end
      @age = @person.age_id
      @level = @person.level_id
    end

    def agenda_init
      event = Event.current

      dances = Dance.ordered.where(heat_length: nil)
      multis = Dance.ordered.where.not(heat_length: nil).where(order: 1..)

      @include_open = event.include_open
      @include_closed = event.include_closed

      pro = @person&.type == 'Professional'

      # current restrictions: no category contains a mix of open/closed/solos/etc, and no
      # category is a "routines" category.
      if pro
        cat_ids = %i{pro_open_category_id pro_closed_category_id pro_solo_category_id pro_multi_category_id}
      else
        cat_ids = %i{open_category_id closed_category_id solo_category_id multi_category_id}
      end

      used = []
      clean = (Category.where(routines: true).count == 0)
      all = dances + multis
      cat_ids.each do |id|
        cats = all.map(&id).compact.uniq
        clean = false if cats.any? {|cat| used.include? cat}
        used += cats
      end

      if (clean || event.agenda_based_entries) and (pro or event.agenda_based_entries)
        if pro
          dance_ids = {
            pro_closed_dances: "Closed",
            pro_open_dances: "Open",
            pro_solo_dances: "Solo",
            pro_multi_dances: "Multi"
          }
        else
          dance_ids = {
            closed_dances: "Closed",
            open_dances: "Open",
            solo_dances: "Solo",
            multi_dances: "Multi"
          }
        end

        @agenda = []
        reorder = nil
        Category.ordered.each do |cat|
          next if cat.pro ^ pro

          # Collect all non-empty dance types for this category
          category_dances = []
          dance_ids.each do |id, name|
            dances = cat.send(id).ordered

            if dances.length > 0
              category_dances << { dances: dances, category: name }
            end
          end

          # If category has both open and closed (or multiple types), add subheaders
          # If category has only one type, no subheader needed
          if category_dances.length > 1
            category_dances.each do |cat_dance|
              @agenda.push(title: "#{cat.name} - #{cat_dance[:category]}",
                          dances: cat_dance[:dances],
                          category: cat_dance[:category])
            end
          elsif category_dances.length == 1
            @agenda.push(title: cat.name,
                        dances: category_dances.first[:dances],
                        category: category_dances.first[:category])
          end
        end
      else
        dances = dances.all.to_a.select {|dance| dance.order > 0} if event.agenda_based_entries and !clean

        @agenda = [
          {title: 'CLOSED CATEGORY', dances: dances, category: 'Closed'},
          {title: 'OPEN CATEGORY', dances: dances, category: 'Open'}
        ]

        unless multis.empty?
          @agenda.push({title: 'MULTI CATEGORY', dances: multis, category: 'Multi'})
        end
      end
    end

    # Group the entry's heats by the form's boxes. shown: the ids of the dances
    # the form has, by category.
    def tally_entry(shown)
      @entries = {'Closed' => {}, 'Open' => {}, 'Multi' => {}, 'Solo' => {}}

      @entry.heats.each do |heat|
        category = box_category(heat, shown)
        dances = (@entries[category] ||= {})
        (dances[box_dance_id(heat, shown)] ||= []) << heat
      end
    end

    # An event with only open or only closed heats may have some of the other
    # kind from before that was chosen. The form counts them with the rest.
    def box_category(heat, shown)
      event = Event.current
      return heat.category if event.include_open == event.include_closed
      return heat.category if shown[heat.category]&.include?(heat.dance_id)
      other = {'Closed' => 'Open', 'Open' => 'Closed'}[heat.category]
      shown[other]&.include?(heat.dance_id) ? other : heat.category
    end

    # A competition that is split has a dance (with a negative order) for each
    # part, but the form may only have a box for the competition as a whole.
    def box_dance_id(heat, shown)
      dance = heat.dance
      return dance.id if dance.order.to_i >= 0 || shown[heat.category]&.include?(dance.id)
      Dance.find_by(name: dance.name, order: 0..)&.id || dance.id
    end

    def update_heats(entry, new: false)
      return unless entry[:entries]
      shown = entry[:entries].keys.to_h { |category| [category, entry[:entries][category].keys.map(&:to_i)] }
      tally_entry(shown)
      before = @entries.transform_values {|dances| dances.transform_values {|heats| heats.count {|heat| heat.number >= 0}}}

      dance_limit = Event.current.dance_limit
      dance_override = self.class.custom_limits?

      @total = 0
      %w(Closed Open Multi Solo).each do |category|
        next unless entry[:entries][category]
        Dance.all.each do |dance|
          # Leave dances that the form didn't have as they are
          next unless shown[category].include? dance.id

          heats = @entries[category][dance.id] || []
          was = new ? 0 : heats.count {|heat| heat.number >= 0}
          wants = entry[:entries][category][dance.id.to_s].to_i
          total = wants + (new ? before.dig(category, dance.id) || 0 : 0)

          if wants != was
            # Check for dance limit violations using the new concern
            if dance_limit || dance_override
              # What the entry will have of those that count together
              together = self.class.effective_category(category) == 'Open/Closed' ? %w(Closed Open) : [category]
              additional_heats = together.sum do |kind|
                there = before.dig(kind, dance.id) || 0
                next there unless shown[kind]&.include? dance.id
                entry[:entries][kind][dance.id.to_s].to_i + (new ? there : 0)
              end

              # Check limit for both lead and follow if they are students
              violations = []

              if self.class.limited?(@entry.lead, dance_override)
                violation = self.class.check_limit_violation(
                  @entry.lead_id, dance, category,
                  additional_heats: additional_heats,
                  exclude_entry_id: @entry.id
                )
                violations << violation if violation
              end

              if self.class.limited?(@entry.follow, dance_override)
                violation = self.class.check_limit_violation(
                  @entry.follow_id, dance, category,
                  additional_heats: additional_heats,
                  exclude_entry_id: @entry.id
                )
                violations << violation if violation
              end

              if violations.any? && wants > was
                violation = violations.first
                limit_text = dance.semi_finals? ? "1 (scrutineering)" : violation[:limit].to_s
                category_text = violation[:category]
                @entry.errors.add(:base, :dance_limit_exceeded,
                  message: "#{dance.name} #{category_text} heats are limited to #{limit_text}.")
                @entries[category][dance.id] = [Heat.new(number: 9999)] * total
                next
              elsif @entry.errors.any?
                # no additional error, but we need to update the entries to match the form
                @entries[category][dance.id] = [Heat.new(number: 9999)] * total
                next
              end
            end

            @total += (wants - was).abs

            (wants...was).each do |index|
              heat = heats[index]
              if heat.number == 0
                heat.destroy!
              elsif heat.number > 0
                heat.update(number: -heat.number)
              end
            end

            (was...wants).each do
              heat = heats.find {|heat| heat.number < 0}
              if heat
                heat.update(number: -heat.number)
              else
                # Determine the correct dance based on multi-level splits
                actual_dance = dance
                if dance.multi_children.any?
                  # This is a multi-dance, check for level splits
                  all_dances = Dance.where(name: dance.name)
                  multi_levels = MultiLevel.where(dance: all_dances).order(:start_level).to_a

                  if multi_levels.any?
                    # Find the appropriate dance for this entry's level and couple type
                    multi_level = multi_levels.find { |ml| entry_matches_multi_level?(@entry, ml) }
                    actual_dance = multi_level.dance if multi_level
                  end
                end

                @heat = Heat.create({
                  number: 0,
                  entry: @entry,
                  category: category,
                  dance: actual_dance
                })

                if category == 'Solo'
                  solo = Solo.new()
                  solo.heat = @heat
                  solo.order = (Solo.maximum(:order) || 0) + 1
                  solo.save!
                end
              end
            end
          end
        end
      end
    end
end
