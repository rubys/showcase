# What an invoice says, for app/typst/invoice.typ. All amounts and counts are
# text, ready to be shown.
module InvoiceHelper
  STUDENT_INVOICE = ['Student', 'Guest', 'Franchisee', 'Studio Staff']

  def invoice_summary
    totals = Hash.new(0)

    rows = @studios.map do |studio|
      invoice = @invoices[studio]
      amounts = { entries: invoice[:dance_count], dances: invoice[:dance_cost], purchases: invoice[:purchases], total: invoice[:total_cost] }
      amounts.each { |name, amount| totals[name] += amount }
      invoice_amounts(amounts).merge(name: studio.name, people: studio.people.count.to_s)
    end

    { rows: rows, total: invoice_amounts(totals).merge(people: @total_count.to_s) }
  end

  # One studio's, instructor's or student's invoice.
  def invoice_data(studio, invoice)
    # each studio may have its own prices
    @cost, @pcost = invoice.values_at(:cost, :pcost)

    {
      title: (@instructor ? @instructor.display_name : studio.name),
      studio: studio.name,
      people: invoice_people(studio, invoice),
      students: (@student ? invoice_students(studio, invoice) : []),
      entries: (@student ? [] : invoice[:entries].map { |names, entries| invoice_entries(names, entries, :studio) })
    }
  end

  private

  def invoice_count(count)
    number_with_precision count, strip_insignificant_zeros: true
  end

  def invoice_amounts(amounts)
    amounts.to_h { |name, amount| [name, name == :entries ? invoice_count(amount) : localized_number(amount)] }
  end

  def invoiced?(person)
    return false if @student && !STUDENT_INVOICE.include?(person.type)
    !@instructor || person == @instructor || person.invoice_to_id == @instructor.id
  end

  # Everybody with something to pay for or something bought, with the totals.
  def invoice_people(studio, invoice)
    totals = Hash.new(0)
    rows = []

    invoice[:dances].keys.select { |person| invoiced? person }.sort_by { |person| person.name.downcase }.each do |person|
      info = invoice[:dances][person]
      bought, price = invoice_purchases(person, studio)
      next if info[:purchases] == 0 && info[:dances] == 0 && bought.empty?

      amounts = { entries: info[:dances], dances: info[:cost], purchases: info[:purchases], total: info[:cost] + info[:purchases] }
      amounts.each { |name, amount| totals[name] += amount }
      rows << invoice_amounts(amounts).merge(name: person.name, bought: bought.join(' + '), price: localized_number(price))
    end

    invoice[:other_charges].sort.each do |name, charge|
      amounts = { entries: charge[:count], dances: charge[:cost], purchases: 0, total: charge[:cost] }
      amounts.each { |key, amount| totals[key] += amount }
      rows << invoice_amounts(amounts).merge(name: name, bought: '', price: localized_number(0))
    end

    { rows: rows, total: invoice_amounts(%i[entries dances purchases total].to_h { |name| [name, totals[name]] }) }
  end

  def invoice_purchases(person, studio)
    return [[], 0] unless person.studio == studio
    purchases = person.selected_options.group_by(&:name)
    purchases["#{person.type} #{person.package.name}"] = [person.package] if person.package_id
    [purchases.map { |name, list| list.length == 1 ? name : "#{list.length} × #{name}" },
     purchases.values.flatten.sum(&:price)]
  end

  # A page or more for each student, or for both of a couple.
  def invoice_students(studio, invoice)
    billed = invoice[:dances].keys.sort_by(&:name).reject do |person|
      person.type != 'Student' || @couples.value?(person.id) || !invoiced?(person) ||
        (!person.package_id && person.options.empty? && invoice[:dances][person].values.sum == 0)
    end
    owed = 0

    billed.map do |person|
      dances = invoice[:dances][person]
      partner = nil

      if @couples.include? person.id
        partner = Person.find(@couples[person.id])
        dances = dances.merge(invoice[:dances][partner]) { |_, one, other| one + other }
      end

      total = dances[:cost] + dances[:purchases]
      owed += total
      costs = invoice_student_costs(person)

      couple = [person, partner].compact
      details = invoice[:entries].filter_map do |names, entries|
        invoice_entries(names, entries, :student, partner) if names.intersect? couple
      end
      charges = invoice_charges(couple, studio, dances[:purchases], details, total)

      last = person == billed.last && @payments&.any?
      {
        names: [person, partner].compact.map(&:display_name),
        rates: invoice_rates(costs),
        charges: charges.map { |name, count, each, amount| { name: name, count: count, each: (each == '' ? '' : localized_number(each)), amount: localized_number(amount) } },
        total: localized_currency(total),
        payments: (last ? invoice_payments(billed.length > 1 ? owed : nil, owed) : nil),
        entries: details
      }
    end
  end

  # What the total is made of: [name, count, price of each, amount], from what's
  # been bought and from the entries that are listed.
  def invoice_charges(couple, studio, purchases, details, total)
    charges = []

    if purchases != 0
      options = couple.select { |person| person.studio == studio }.flat_map(&:selected_options)
      registration = purchases - options.sum(&:price)
      package = couple.first.package&.name || 'Registration'
      charges << [package, '', '', registration] if couple.first.package || registration != 0

      options.group_by { |option| [option.name, option.price] }.each do |(name, price), list|
        charges << [name, list.length.to_s, price, price * list.length]
      end
    end

    details.flat_map { |entries| entries[:billed] }.group_by(&:first).each do |name, billed|
      count, amount = billed.sum { |_, count, _| count }, billed.sum { |_, _, amount| amount }
      each = billed.map { |_, count, amount| (amount / count).to_f.round(4) }.uniq
      charges << [name, invoice_count(count), (each.one? ? each.first : ''), amount]
    end

    other = total - charges.sum(&:last)
    charges << ['Adjustment', '', '', other] if other.abs >= 0.005
    charges
  end

  def invoice_student_costs(person)
    heat, solo, multi = @heat_cost, @solo_cost, @multi_cost
    heat -= 5 if ENV['RAILS_APP_DB'] == '2024-laval' && person.age.category.start_with?('J')
    if @track_ages && (costs = person.age&.costs)
      heat = costs.heat_cost || heat
      solo = costs.solo_cost || solo
      multi = costs.multi_cost || multi
    end
    { freestyles: heat, solos: solo, multis: multi }
  end

  def invoice_rates(costs)
    rates = [['Freestyles', costs[:freestyles]]]
    rates << ['Routines', costs[:solos]] if costs[:solos] > 0
    rates += @cost.except('Closed', 'Open', 'Solo', 'Multi').to_a
    rates << ['Multi-dance events', costs[:multis]] if costs[:multis]&.> 0
    rates.map { |name, cost| { name: name, cost: "#{localized_currency(cost)} per entry" } }
  end

  def invoice_payments(everyone, owed)
    {
      everyone: everyone && localized_currency(everyone),
      paid: @payments.map { |payment| { date: payment.date&.strftime('%b %d, %Y').to_s, amount: "-#{localized_currency(payment.amount)}" } },
      due: localized_currency(owed - (@total_payments || 0))
    }
  end

  # A couple's entries, by dance.
  def invoice_entries(names, entries, kind, partner = nil)
    @invoice_age_costs ||= @track_ages ? AgeCost.all.index_by(&:age_id) : {}
    count = total = 0
    billed = []

    # scratched heats have negative numbers, and aren't billed
    heats = entries.flat_map(&:heats).reject { |heat| heat.number < 0 }.sort_by { |heat| [heat.entry.level_id, heat.entry.age_id, heat.category, heat.dance.name] }
    rows = heats.group_by { |heat|
      dance = heat.dance.name
      dance += " / #{heat.solo.combo_dance.name}" if heat.category == 'Solo' && heat.solo&.combo_dance
      [heat.category, dance, heat.entry.level.name, heat.entry.subject_category(@track_ages)]
    }.map do |(category, dance, level, age), group|
      heat = group.first
      pros = heat.entry.lead.type == 'Professional' && heat.entry.follow.type == 'Professional'
      split = invoice_split(heat, pros, kind, partner)
      cost = invoice_cost(heat, pros)
      level = 'Pro Solo' if pros && category == 'Solo'

      count += group.length.to_f / split
      total += cost / split * group.length
      billed << [invoice_charge_name(heat), group.length.to_f / split, cost * group.length / split.to_f]
      { category: category, dance: dance, level: level, age: age,
        count: invoice_count(group.length.to_f / split), amount: localized_number(cost * group.length / split) }
    end

    { names: names.map(&:name).join(' / '), rows: rows, count: invoice_count(count), total: localized_number(total), billed: billed }
  end

  def invoice_charge_name(heat)
    return heat.dance.name if heat.dance.cost_override
    return heat.dance_category.base_category.name if heat.dance_category&.cost_override
    { 'Solo' => 'Routines', 'Multi' => 'Multi-dance events' }.fetch(heat.category, 'Freestyles')
  end

  # How many share what an entry costs.
  def invoice_split(heat, pros, kind, partner)
    lead, follow = heat.entry.lead, heat.entry.follow

    if lead.type == 'Student' && follow.type == 'Student'
      return 1 if lead == partner || follow == partner
      # a studio's invoice lists the entry once, for both of them
      return 1 if kind == :studio && lead.studio_id == follow.studio_id
      2
    elsif pros && heat.category == 'Solo'
      (@instructor && !@student) || lead.studio_id != follow.studio_id ? 2 : 1
    else
      1
    end
  end

  def invoice_cost(heat, pros)
    entry = heat.entry
    category = heat.category
    category = heat.dance_category.base_category.name if heat.dance_category&.cost_override
    category = heat.dance.name if heat.dance.cost_override

    cost = (pros || (@instructor && !@student) ? @pcost : @cost)[category] || 0
    cost -= 5 if ENV['RAILS_APP_DB'] == '2024-laval' && entry.age.category.start_with?('J')
    @invoice_age_costs[entry.age_id]&.for(heat.category) || cost
  end
end
