class DancesController < ApplicationController
  include EntryForm
  include DanceLimitCalculator
  before_action :set_dance, only: %i[ show edit update destroy agenda heats ]
  before_action :edit_whole_dance, only: :edit

  # GET /dances or /dances.json
  def index
    @dances = Dance.includes(:open_category, :closed_category, :solo_category, :multi_category).ordered.all
    @heats = Heat.where(number: 1..).group(:dance_id).distinct.count(:number)
    @entries = Heat.where(number: 1..).group(:dance_id).count
    @songs = Song.group(:dance_id).count

    @separate = @dances.select {|dance| dance.order < 0}.group_by(&:name)

    @dances.each do |dance|
      next if dance.order < 0
      separate = @separate[dance.name]
      next unless separate
      separate.each do |separate_dance|
        @heats[dance.id] = (@heats[dance.id] || 0) + (@heats[separate_dance.id] || 0)
        @entries[dance.id] = (@entries[dance.id] || 0) + (@entries[separate_dance.id] || 0)

        if @songs[dance.id] || @songs[separate_dance.id]
          @songs[dance.id] = (@songs[dance.id] || 0) + (@songs[separate_dance.id] || 0)
        end
      end
    end
  end

  # GET /dances/1 or /dances/1.json
  def show
  end

  # GET /dances/new
  def new
    @dance ||= Dance.new

    form_init
  end

  # GET /dances/1/edit
  def edit
    form_init

    @locked = Event.current.locked?
  end

  # POST /dances or /dances.json
  def create
    @dance = Dance.new(dance_params)

    @dance.order = (Dance.maximum(:order) || 0) + 1

    if dance_params[:multi]
      dance_params[:multi].each do |dance, count|
        next if count.to_i == 0
        @dance.multi_dances.build(parent: @dance, dance: Dance.find_by_name(dance), slot: count.to_i)
      end
    end

    respond_to do |format|
      if @dance.save
        format.html { redirect_to dances_url, notice: "#{@dance.name} was successfully created." }
        format.json { render :show, status: :created, location: @dance }
      else
        new
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @dance.errors, status: :unprocessable_content }
      end
    end
  end

  # PATCH/PUT /dances/1 or /dances/1.json
  def update
    respond_to do |format|
      if update_with_copies
        format.html { redirect_to dances_url, notice: "#{@dance.name} was successfully updated." }
        format.json { render :show, status: :ok, location: @dance }
      else
        edit
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @dance.errors, status: :unprocessable_content }
      end
    end
  end

  # POST /dances/drop
  def drop
    source = Dance.find(params[:source].to_i)
    target = Dance.find(params[:target].to_i)

    if source.order > target.order
      dances = Dance.where(order: target.order..source.order).ordered
      new_order = dances.map(&:order).rotate(1)
    else
      dances = Dance.where(order: source.order..target.order).ordered
      new_order = dances.map(&:order).rotate(-1)
    end

    Dance.transaction do
      dances.zip(new_order).each do |dance, order|
        dance.order = order
        dance.save! validate: false
      end

      raise ActiveRecord::Rollback unless dances.all? {|dance| dance.valid?}
    end

    index
    flash.now.notice = "#{source.name} was successfully moved."

    respond_to do |format|
      format.turbo_stream { render turbo_stream: turbo_stream.replace('dances',
        render_to_string(:index, layout: false))}
      format.html { redirect_to dances_url }
    end
  end

  def form
    @dances = Dance.where(heat_length: nil, order: 0..).ordered.all
    @columns = Dance.maximum(:col) || 4
  end

  def form_update
    if params[:commit] == 'Reset'
      Dance.update_all(row: nil, col: nil)

      redirect_to form_dances_url, notice: "Form reset."
    else
      Dance.transaction do
        params[:dance].each do |id, position|
          dance = Dance.find(id)
          dance.row = position['row'].to_i
          dance.col = position['col'].to_i
          dance.save! validate: false
        end
      end

      render plain: "Dance form updated"
    end
  end

  # DELETE /dances/1 or /dances/1.json
  def destroy
    Dance.transaction do
      hidden_copies(@dance).each(&:destroy!)
      @dance.destroy!
    end

    respond_to do |format|
      format.html { redirect_to dances_url, status: 303, notice: "#{@dance.name} was successfully removed." }
      format.json { head :no_content }
    end
  end

  def agenda
    @solo = Solo.find(params[:solo_id]) if params[:solo_id].present?

    # What the menu is for, as solos and heats each have their own
    @heat = Heat.new unless params[:solo]

    if params[:solo] && (@solo&.category_override_id || Category.where(routines: true).any?) && !Event.current.agenda_based_entries?
      @overrides = routine_categories(@dance, @solo)
    else
      @categories = params[:solo] ? solo_dance_categories(@dance, @solo) : dance_categories(@dance)
    end

    respond_to do |format|
      format.turbo_stream { render turbo_stream: turbo_stream.replace('category-override',
        render_to_string(partial: 'categories'))}
      format.html { redirect_to people_certificates_url }
    end
  end

  def heats
    # Get all people with heats for this dance using the centralized concern
    @people_with_heats = self.class.people_with_heats_for_dance(@dance)

    # Sort by total count (descending), then by person name
    @people_with_heats.sort_by! { |item| [-item[:total_count], item[:person].name, item[:category], item[:person].id] }

    # Get dance limit information
    @dance_limit = @dance.effective_limit
    @overall_limit = Event.current.dance_limit
    @custom_limits = self.class.custom_limits?
    @people_with_heats.each {|item| item[:limit] = @dance_limit if self.class.limited?(item[:person], @custom_limits)}

    # Get count of unique heat numbers for this dance (Closed/Open only)
    @unique_heats = Heat.joins(:dance)
                       .where(dances: { id: @dance.id })
                       .where(category: ['Closed', 'Open'])
                       .distinct
                       .count(:number)

    # Get total entries count for this dance (Closed/Open only)
    @total_heats = Heat.joins(:dance)
                      .where(dances: { id: @dance.id })
                      .where(category: ['Closed', 'Open'])
                      .count

    @max_heat_sizes = [@dance.closed_category&.max_heat_size, @dance.open_category&.max_heat_size].compact.uniq
  end

  def trophies
    # Get all multi-dances (dances with heat_length set)
    multi_dances = Dance.where(order: 1.., heat_length: 1..).ordered

    @trophy_counts = []

    multi_dances.each do |dance|
      # Get all splits for this dance, ordered to match entries index display
      # Order by couple_type, start_level, start_age (same as MultiLevel ordering in entries controller)
      all_splits = MultiLevel.joins(:dance)
        .where(dances: { name: dance.name })
        .order(:couple_type, :start_level, :start_age)
        .pluck(:dance_id)

      # If no MultiLevel records exist, fall back to the main dance
      all_splits = [dance.id] if all_splits.empty?

      dance_data = {
        id: dance.id,
        name: dance.name,
        splits: []
      }

      all_splits.each do |split_id|
        # Count entries for this split
        entry_count = Heat.where(dance_id: split_id, category: 'Multi').where('number > 0').count

        next if entry_count == 0

        # Get split name from MultiLevel if exists
        ml = MultiLevel.find_by(dance_id: split_id)
        split_name = ml&.name

        # Calculate trophy counts based on number of entries
        # 1 entry = 1 first place
        # 2 entries = 1 first, 1 second
        # 3+ entries = 1 first, 1 second, 1 third
        first_place = entry_count >= 1 ? 1 : 0
        second_place = entry_count >= 2 ? 1 : 0
        third_place = entry_count >= 3 ? 1 : 0

        dance_data[:splits] << {
          name: split_name,
          entries: entry_count,
          first: first_place,
          second: second_place,
          third: third_place
        }
      end

      @trophy_counts << dance_data if dance_data[:splits].any?
    end

    # Calculate totals
    @totals = {
      first: @trophy_counts.sum { |d| d[:splits].sum { |s| s[:first] } },
      second: @trophy_counts.sum { |d| d[:splits].sum { |s| s[:second] } },
      third: @trophy_counts.sum { |d| d[:splits].sum { |s| s[:third] } }
    }
  end

  private
    def form_init
      @event = Event.current

      @categories = Category.ordered.pluck(:name, :id)

      @affinities = Category.all.map do |category|
        dances = category.open_dances + category.closed_dances + category.solo_dances

        associations = {}
        open = dances.map(&:open_category_id).uniq
        closed = dances.map(&:closed_category_id).uniq
        solo = dances.map(&:solo_category_id).uniq

        if open.length == 1
          associations[:dance_open_category_id] = open.first
        end

        if closed.length == 1
          associations[:dance_closed_category_id] = closed.first
        end

        if solo.length == 1
          associations[:dance_solo_category_id] = solo.first
        end

        [category.id, associations]
      end.to_h
    end

    # Use callbacks to share common setup or constraints between actions.
    def set_dance
      @dance = Dance.find(params[:id])
    end

    # A dance has hidden copies when it's also in a category of routines, or one for professionals. They're
    # found by its name. (Those of a multi-dance are its splits.)
    def hidden_copies(dance)
      return [] if dance.order < 0 || dance.heat_length
      Dance.where(name: dance.name, order: ...0, heat_length: nil).to_a
    end

    # Copies have their own categories, but not their own name, price or limit
    def update_with_copies
      Dance.transaction do
        copies = hidden_copies(@dance)
        next false unless @dance.update(dance_params)

        changed = @dance.saved_changes.slice(*%w[name cost_override limit]).transform_values(&:last)
        copies.each { |copy| copy.update!(changed) } if changed.any?
        true
      end
    end

    # Lists of solos link to the dance that a heat is on, which may be a hidden copy, or a multi-dance
    def edit_whole_dance
      whole = @dance.order < 0 ? Dance.find_by(name: @dance.name, order: 0..) || @dance : @dance

      if whole.heat_length
        redirect_to edit_multi_path(whole)
      elsif whole != @dance
        redirect_to edit_dance_path(whole)
      end
    end

    # Only allow a list of trusted parameters through.
    def dance_params
      params.expect(dance: [:name, :category,
        :closed_category_id, :open_category_id, :solo_category_id,
        :heat_length, :multi_category_id, :multi, :limit, :cost_override])
    end
end
