class MultisController < ApplicationController
  before_action :set_multi, only: %i[ show edit update destroy ]
  before_action :setup_form, only: %i[ new edit ]

  # GET /multis or /multis.json
  def index
    @multis = Multi.all
  end

  # GET /multis/1 or /multis/1.json
  def show
  end

  # GET /multis/new
  def new
  end

  # GET /multis/1/edit
  def edit
    @dance.multi_children.each do |multi|
      @multi[multi.dance.name] = multi.slot
    end

    @url = multi_path(@dance.id)
  end

  # POST /multi/categories/:category or /multi/categories/:category.json
  def create
    @dance = Dance.new(dance_params.except(:multi, :semi_finals))

    @dance.order = (Dance.maximum(:order) || 0) + 1

    respond_to do |format|
      if @dance.save
        update_multis dance_params[:multi]
        format.html { redirect_to dances_url, notice: "#{@dance.name} was successfully created." }
        format.json { render :show, status: :created, location: @dance }
      else
        setup_form
        format.html { render :new, status: :unprocessable_content }
        format.json { render json: @dance.errors, status: :unprocessable_content }
      end
    end
  end

  # PATCH/PUT /multis/1 or /multis/1.json
  def update
    splits = splits_of(@dance)

    respond_to do |format|
      if @dance.update(dance_params.except(:multi))
        changed = @dance.saved_changes.slice(*%w[name heat_length multi_category_id cost_override]).transform_values(&:last)
        splits.each { |split| split.update!(changed) }

        dances = @dance.multi_children.map { |multi| [multi.dance_id, multi.slot] }.sort
        update_multis dance_params[:multi]
        children = @dance.multi_children.reload.map { |multi| [multi.dance_id, multi.slot] }.sort
        copy_multis children, splits if children != dances

        # Sync semi_finals flag to split dances (dances with same name and negative order)
        if dance_params[:semi_finals].present?
          Dance.where(name: @dance.name, order: ...0).update_all(semi_finals: @dance.semi_finals)
        end

        format.html { redirect_to dances_url, notice: "#{@dance.name} was successfully updated." }
        format.json { render :show, status: :ok, location: @multi }
      else
        setup_form
        @url = multi_path(@dance)
        format.html { render :edit, status: :unprocessable_content }
        format.json { render json: @multi.errors, status: :unprocessable_content }
      end
    end
  end

  # DELETE /multis/1 or /multis/1.json
  def destroy
    # A split without its multi-dance isn't listed anywhere, but its heats would still be scheduled
    splits_of(@dance).each(&:destroy)
    @dance.destroy

    respond_to do |format|
      format.html { redirect_to dances_url, status: 303, notice: "#{@dance.name} was successfully removed." }
      format.json { head :no_content }
    end
  end

  private
    # Use callbacks to share common setup or constraints between actions.
    def set_multi
      @dance = Dance.find(params[:id])
    end

    def setup_form
      @dance ||= Dance.new
      @dance.heat_length ||= 3

      @dances = Dance.ordered.where(heat_length: nil, order: 0..)
      # What was chosen, if it couldn't be saved
      @multi = params[:dance] ? dance_params[:multi].to_h.transform_values(&:to_i).select { |_, slot| slot > 0 } : {}

      @categories = Category.ordered.pluck(:name, :id)

      previous = Dance.where.not(multi_category_id: nil).select(:multi_category_id).distinct.pluck(:multi_category_id)
      @dance.multi_category_id ||= previous.first if previous.length == 1 && @dance.new_record? && !params[:dance]

      @url = multis_path

      @columns = Dance.maximum(:col)
    end

    # Only allow a list of trusted parameters through.
    def dance_params
      params.expect(dance: [:name,
        :heat_length, :multi_category_id, :dances, :cost_override, :semi_finals, { multi: {} }])
    end

    # The hidden dances of a competition that's split
    def splits_of(dance)
      return [] if dance.order < 0
      Dance.where(name: dance.name, order: ...0).where.not(heat_length: nil).to_a
    end

    def copy_multis children, splits
      splits.each do |split|
        split.multi_children.destroy_all
        children.each { |dance_id, slot| Multi.create! parent: split, dance_id: dance_id, slot: slot }
      end
    end

    def update_multis dances
      return if dances.nil?

      multis = @dance.multi_children

      # A dance may have hidden copies with the same name, which aren't a choice
      Dance.where(heat_length: nil).each do |dance|
        slot = dance.order < 0 ? 0 : dances[dance.name].to_i
        multi = multis.find {|multi| multi.dance_id == dance.id}

        if slot == 0
          multi.destroy if multi
        elsif !multi
          Multi.create! parent: @dance, dance: dance, slot: slot
        elsif multi.slot != slot
          multi.slot = slot
          multi.save!
        end
      end
    end
end
