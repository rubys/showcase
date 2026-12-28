module EntryForm
  def form_init(id = nil, entry = nil)
    event = Event.current
    @person ||= Person.find(id) if id
    @person ||= Person.nobody if @studio

    # Nobody can be a student too, but isn't whose form this is, and nor is
    # someone else in a formation: they'd take the place of one of the couple
    if entry and (@person&.type != 'Student' or @person.id == 0 or ![entry.lead_id, entry.follow_id].include?(@person.id))
      if entry.follow.type == "Student" and entry.follow.id != 0
        @person = entry.follow
      else
        @person = entry.lead
      end
    end

    if @person
      studio = @studio || @person.studio
      studios = [studio] + studio.pairs

      seeking = case @person.role
      when 'Leader'
          ['Follower']
      when 'Follower'
          ['Leader']
      else
        if entry and entry.follow == @person
          @role = 'Follower'
        else
          @role = 'Leader'
        end

        ['Leader', 'Follower']
      end

      seeking = ['Leader', 'Follower'] if @formation
      @seeking = seeking

      instructors = Person.where(type: 'Professional', studio: studios,
        role: [*seeking, 'Both']).by_name

      if @person.type == "Professional"
        more = Person.where(type: 'Professional',
          role: [*seeking, 'Both']).by_name - instructors
        instructors += more
        @students = []
      else
        @students = Person.where(type: 'Student', studio: studio,
          role: [*seeking, 'Both']).by_name +
          Person.where(type: 'Student', studio: studio.pairs,
          role: [*seeking, 'Both']).by_name
      end

      @avail = instructors + @students
      surname = @person.name.split(',').first + ','
      spouse = @avail.find {|person| person.name.start_with? surname}
      @avail = ([spouse] + @avail).uniq if spouse
      @avail.delete(@person)

      if @person.role == 'Both'
        @boths = @avail.select {|person| person.role == 'Both'}.map(&:id)
      end

      # Add Nobody option first if partnerless entries are enabled
      if event.partnerless_entries && @person.type == 'Student'
        nobody = Person.find_by(id: 0)
        if nobody
          @avail = {'Nobody' => 0}.merge(@avail.map {|person| [person.display_name, person.id]}.to_h)
        else
          @avail = @avail.map {|person| [person.display_name, person.id]}.to_h
        end
      else
        @avail = @avail.map {|person| [person.display_name, person.id]}.to_h
      end
      @instructors = Person.where(type: 'Professional', studio: studios).
        all.map {|person| [person.display_name, person.id]}.sort.to_h
    else
      @followers = Person.where(role: %w(Follower Both)).by_name.pluck(:name, :id)
      @leads = Person.where(role: %w(Leader Both)).by_name.pluck(:name, :id)
      @instructors = Person.where(type: 'Professional').by_name.pluck(:name, :id)
      @students = Person.where(type: 'Student').by_name
    end

    @ages = Age.all.order(:id).map {|age| [age.description, age.id]}
    @levels = Level.all.order(:id).map {|level| [level.name, level.id]}
    if event.solo_level_id
      if @solo
        @levels.select! {|name, id| id >= event.solo_level_id}
      else
        @levels.select! {|name, id| id < event.solo_level_id}
      end
    end

    @entries = {'Closed' => {}, 'Open' => {}, 'Multi' => {}, 'Solo' => {}}

    @columns = Dance.maximum(:col) || 4

    @track_ages = event.track_ages

    # Set instructor if we have an existing entry
    @instructor = entry.instructor_id if entry
  end

  # Offer what an entry has now, even if it no longer would be offered: the
  # browser would submit the first of a menu that doesn't have it
  def keep_choices(entry, partner)
    unless @avail.values.include?(partner.id)
      @avail[partner.display_name] = partner.id
      @instructors[partner.display_name] = partner.id if partner.type == 'Professional'
    end

    instructor = entry.instructor
    if instructor && !@instructors.values.include?(instructor.id)
      @instructors[instructor.display_name] = instructor.id
    end

    unless entry.level.nil? || @levels.any? { |_name, id| id == entry.level_id }
      @levels << [entry.level.name, entry.level_id]
    end
  end

  # Offer the dance a solo has now, even if it no longer would be offered. A part
  # of a dance that's split takes the place of the whole.
  def keep_dance(dances, dance)
    return dances if dance.nil? || dances.any? { |_name, id| id == dance.id }

    if dances.any? { |name, _id| name == dance.name }
      dances.map { |name, id| [name, name == dance.name ? dance.id : id] }
    else
      dances + [[dance.name, dance.id]]
    end
  end

  def find_or_create_entry(params)
    @person = Person.find(params[:primary] || 0)
    partner = Person.find(params[:partner] || 0)

    if @person.role == "Follower" || partner.role == 'Leader' || params[:role] == 'Follower'
      lead = partner
      follow = @person
    else
      lead = @person
      follow = partner
    end

    if lead.type == 'Professional' or follow.type == 'Professional'
      instructor = nil
    else
      instructor = params[:instructor_id] || params[:instructor]
    end

    level = Level.find_by(id: params[:level])
    if not level and params[:level] == '0'
      level = Level.create!(id: 0, name: 'All Levels')
    end

    if not params[:age]
      age = Age.order(:id).first
    else
      age = Age.find_by(id: params[:age])
      if not age and params[:age] == '0'
        age = Age.create!(id: 0, category: '*', description: 'All Ages')
      end
    end

    Entry.find_or_initialize_by(
      lead: lead,
      follow: follow,
      age: age,
      level: level,
      instructor_id: instructor
    )
  end

  # The dance's own category, and those for routines
  def routine_categories(dance, solo = nil)
    usual = Solo.usual_category(dance, solo&.heat&.entry&.pro)
    # With no category, as it is for now rather than the first routine there is
    choices = [usual ? [usual.name, usual.id] : ['None', '']]
    choices += Category.where(routines: true).order(:id).map {|category| [category.name, category.id]}

    current = solo&.category_override
    choices << [current.name, current.id] if current
    choices.uniq
  end

  # Where the solo would be anyway isn't an override: that would make a routine
  # of it, and leave it behind if the dance is moved to another category
  def choose_category(solo, id)
    category = Category.find(id.to_i) unless id.blank?
    return if category && solo.category_override.nil? && category == Solo.usual_category(solo.heat.dance, solo.heat.entry.pro)
    solo.category_override = category
  end

  # A dance that's in no category itself, but whose parts are, is a choice too
  def solo_dance_categories(dance, solo)
    choices = dance_categories(dance, true)
    return choices if choices.length < 2 || choices.any? { |_name, id| id == dance.id }

    usual = Solo.usual_category(dance, solo&.heat&.entry&.pro)
    [[usual&.name || 'None', dance.id]] + choices
  end

  def dance_categories(dance, solo=false)
    if solo
      Dance.where(name: dance.name).select {|dance| dance.solo_category}.
        sort_by {|dance| dance.solo_category.order || 0}.
        map {|dance| [dance.solo_category.name, dance.id]}
    else
      Dance.where(name: dance.name).select {|dance| dance.freestyle_category}.
        sort_by {|dance| dance.freestyle_category.order || 0}.
        map {|dance| [dance.freestyle_category.name, dance.id]}
    end
  end
end
