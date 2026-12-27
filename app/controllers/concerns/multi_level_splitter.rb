# frozen_string_literal: true

# Handles splitting multi-dances into competition divisions by couple type, level, and age.
#
# Multi-dances can be split into separate competition groups (each with its own Dance record)
# based on three layered criteria:
#   1. Couple type (e.g., Pro-Am vs Amateur Lead vs Amateur Follow vs Amateur Couple)
#   2. Level (e.g., Bronze vs Silver vs Gold)
#   3. Age (e.g., 20-40 vs 50+)
#
# Each split creates a new Dance record with negative order (to distinguish from the original)
# and a MultiLevel record to track the split criteria.
module MultiLevelSplitter
  extend ActiveSupport::Concern

  private

    # ===== HELPER METHODS =====

    # Format a multi-level name from level range
    def format_multi_level_name(start_level_obj, stop_level_obj)
      if start_level_obj.id == stop_level_obj.id
        start_level_obj.name
      else
        "#{start_level_obj.name} - #{stop_level_obj.name}"
      end
    end

    # Format level name from level IDs, which may be of levels that have been removed since
    def format_level_name_from_ids(start_level_id, stop_level_id)
      levels = Level.where(id: start_level_id..stop_level_id).order(:id).to_a
      return "Level #{start_level_id}" if levels.empty?

      format_multi_level_name(levels.first, levels.last)
    end

    # Format full name with optional couple_type prefix
    def format_full_name(couple_type, start_level_id, stop_level_id, start_age_id = nil, stop_age_id = nil)
      level_part = format_level_name_from_ids(start_level_id, stop_level_id)

      # Add age range if present
      if start_age_id.present? && stop_age_id.present?
        ages = Age.where(id: start_age_id..stop_age_id).order(:id).to_a
        level_part = "#{level_part} #{format_age_range_name(ages.first, ages.last)}" if ages.any?
      end

      # Add couple type prefix for non-Pro-Am splits
      if couple_type.present? && couple_type != 'Pro-Am'
        "#{couple_type} - #{level_part}"
      else
        level_part
      end
    end

    # Format age range name from age objects
    def format_age_range_name(start_age_obj, stop_age_obj)
      if start_age_obj.id == stop_age_obj.id
        start_age_obj.description
      else
        "#{start_age_obj.description} - #{stop_age_obj.description}"
      end
    end

    # Name a multi_level for everything that it's split by
    def rename_multi_level(ml)
      ml.update!(name: format_full_name(ml.couple_type, ml.start_level, ml.stop_level, ml.start_age, ml.stop_age))
    end

    # Get base name without couple type prefix
    def base_name_without_couple(multi_level)
      name = multi_level.name
      # Remove any "Pro-Am - ", "Amateur Couple - ", etc. prefix
      name.sub(/^(Pro-Am|Amateur Couple|Amateur Lead|Amateur Follow) - /, '')
    end

    # Calculate next negative order for split dances
    def next_negative_order
      [Dance.minimum(:order), 0].min - 1
    end

    # Create a split dance (copy of original with negative order)
    def create_split_dance(original_dance)
      Dance.create!(
        name: original_dance.name,
        order: next_negative_order,
        heat_length: original_dance.heat_length,
        semi_finals: original_dance.semi_finals,
        cost_override: original_dance.cost_override,
        open_category_id: original_dance.open_category_id,
        closed_category_id: original_dance.closed_category_id,
        solo_category_id: original_dance.solo_category_id,
        multi_category_id: original_dance.multi_category_id,
        pro_open_category_id: original_dance.pro_open_category_id,
        pro_closed_category_id: original_dance.pro_closed_category_id,
        pro_solo_category_id: original_dance.pro_solo_category_id,
        pro_multi_category_id: original_dance.pro_multi_category_id
      )
    end

    # Copy multi_children from one dance to another
    def copy_multi_children(from_dance, to_dance)
      from_dance.multi_children.each do |child|
        Multi.create!(parent_id: to_dance.id, dance_id: child.dance_id, slot: child.slot)
      end
    end

    # Create a split dance with multi_children copied
    def create_split_dance_with_children(original_dance)
      new_dance = create_split_dance(original_dance)
      copy_multi_children(original_dance, new_dance)
      new_dance
    end

    # Remove a split's own dance. Its heats go back to the multi-dance: destroying a dance
    # destroys the heats, and their scores, too.
    def remove_split_dance(dance)
      return unless dance.order < 0

      original_dance = Dance.find_by(name: dance.name, order: 0..)
      return unless original_dance

      Heat.where(dance_id: dance.id).update_all(dance_id: original_dance.id)
      Dance.find(dance.id).destroy!
    end

    # Check if we're back to a single multi_level and clean up if so
    def cleanup_if_single_remaining(all_dances, check_age_range: false)
      remaining_multi_levels = MultiLevel.where(dance: all_dances).to_a

      if remaining_multi_levels.length == 1
        remaining = remaining_multi_levels.first

        # If check_age_range is true, only cleanup if age range is nil
        if !check_age_range || (remaining.start_age.nil? && remaining.stop_age.nil?)
          remaining.destroy!
          all_dances.where(order: ...0).each { |dance| remove_split_dance(dance) }
          return true
        end
      end
      false
    end

    # Reassign all heats across all multi-dances to their correct split dances.
    # Called before scheduling to ensure heats are on correct dances.
    def reassign_all_multi_dance_heats
      # Find all dance names that have MultiLevel splits
      dance_names = Dance.joins(:multi_levels).distinct.pluck(:name)
      dance_names.each { |name| reassign_heats_to_splits(name) }
    end

    # Reassign all heats to their correct split dances based on current MultiLevel configuration.
    # This ensures heats are on the correct dance regardless of the order splits were created.
    def reassign_heats_to_splits(dance_name)
      all_dances = Dance.where(name: dance_name)
      multi_levels = MultiLevel.where(dance: all_dances).to_a

      return if multi_levels.empty?

      # Get all heats for this dance name
      all_heats = Heat.where(dance: all_dances).includes(entry: [:lead, :follow, :level, :age])

      all_heats.each do |heat|
        # Find the multi_level that matches this heat's entry
        matching_ml = multi_levels.find { |ml| entry_matches_multi_level?(heat.entry, ml) }

        if matching_ml && heat.dance_id != matching_ml.dance_id
          heat.update_column(:dance_id, matching_ml.dance_id)
        end
      end
    end

    # Group heats by couple type based on split type
    def group_heats_by_couple_type(heats, couple_split_type)
      heats_by_type = {}
      heats.each do |heat|
        ct = determine_couple_type(heat.entry)
        mapped_type = case ct
        when 'Amateur Lead'
          couple_split_type == 'amateur_lead_follow' ? 'Amateur Lead' : 'Pro-Am'
        when 'Amateur Follow'
          couple_split_type == 'amateur_lead_follow' ? 'Amateur Follow' : 'Pro-Am'
        when 'Amateur Couple'
          'Amateur Couple'
        else
          'Pro-Am'
        end
        heats_by_type[mapped_type] ||= []
        heats_by_type[mapped_type] << heat
      end
      heats_by_type
    end

    # Get split couple types based on split type parameter
    def split_couple_types_for(couple_split_type)
      case couple_split_type
      when 'pro_am_vs_amateur'
        ['Pro-Am', 'Amateur Couple']
      when 'amateur_lead_follow'
        ['Amateur Lead', 'Amateur Follow', 'Amateur Couple']
      end
    end

    # Determine the couple type for an entry
    # Returns: 'Professional', 'Amateur Lead', 'Amateur Follow', or 'Amateur Couple'
    # - Professional = Pro + Pro
    # - Amateur Lead = Pro-Am where the student is the lead
    # - Amateur Follow = Pro-Am where the student is the follow
    # - Amateur Couple = Student + Student
    def determine_couple_type(entry)
      lead_type = entry.lead.type
      follow_type = entry.follow.type

      if lead_type == 'Professional' && follow_type == 'Professional'
        'Professional'
      elsif lead_type == 'Student' && follow_type == 'Professional'
        # Student leading, Pro following = Amateur Lead
        'Amateur Lead'
      elsif lead_type == 'Professional' && follow_type == 'Student'
        # Pro leading, Student following = Amateur Follow
        'Amateur Follow'
      elsif lead_type == 'Student' && follow_type == 'Student'
        'Amateur Couple'
      else
        'Amateur Couple'
      end
    end

    # Check if an entry matches a multi_level's criteria
    def entry_matches_multi_level?(entry, ml)
      # Check level range
      return false unless entry.level_id >= ml.start_level && entry.level_id <= ml.stop_level

      # Check age range if specified
      if ml.start_age.present? && ml.stop_age.present?
        return false unless entry.age_id >= ml.start_age && entry.age_id <= ml.stop_age
      end

      # Check couple type if specified
      if ml.couple_type.present?
        entry_couple_type = determine_couple_type(entry)
        case ml.couple_type
        when 'Pro-Am'
          # Pro-Am matches both Amateur Lead and Amateur Follow
          return false unless ['Amateur Lead', 'Amateur Follow'].include?(entry_couple_type)
        when 'Amateur Couple'
          return false unless entry_couple_type == 'Amateur Couple'
        when 'Amateur Lead'
          return false unless entry_couple_type == 'Amateur Lead'
        when 'Amateur Follow'
          return false unless entry_couple_type == 'Amateur Follow'
        end
      end

      true
    end

    #
    # LEVEL SPLIT METHODS
    #

    # Initial level split when no multi_levels exist yet
    def perform_initial_split(dance_id, split_level)
      original_dance = Dance.find(dance_id)

      # Get level range from heats
      heats = Heat.where(dance_id: dance_id).includes(entry: :level)
      level_ids = heats.map { |h| h.entry.level_id }.uniq.sort
      min_level = level_ids.min
      max_level = level_ids.max

      return if split_level >= max_level # No split needed

      # Create new dance with multi_children
      new_dance = create_split_dance_with_children(original_dance)

      # Create first multi_level
      MultiLevel.create!(
        name: format_level_name_from_ids(min_level, split_level),
        dance: original_dance,
        start_level: min_level,
        stop_level: split_level
      )

      # Create second multi_level
      MultiLevel.create!(
        name: format_level_name_from_ids(split_level + 1, max_level),
        dance: new_dance,
        start_level: split_level + 1,
        stop_level: max_level
      )

      # Move heats to new dance
      heats.each do |heat|
        if heat.entry.level_id > split_level
          heat.update_columns(dance_id: new_dance.id)
        end
      end
    end

    # Update an existing level split (shrink or expand). Heats are moved by reassign_heats_to_splits.
    def perform_update_split(multi_level_id, new_stop)
      multi_level = MultiLevel.find(multi_level_id)
      old_start, old_stop = multi_level.start_level, multi_level.stop_level
      return if new_stop == old_stop || new_stop < old_start

      # Level splits should only affect siblings within the same couple_type group
      all_dances = Dance.where(name: multi_level.dance.name)
      siblings = MultiLevel.where(dance: all_dances, couple_type: multi_level.couple_type)
        .order(:start_level, :start_age).to_a

      # Levels are split before ages, so those that split the same levels by age change together
      same_levels = siblings.select { |ml| ml.start_level == old_start && ml.stop_level == old_stop }
      following = siblings.select { |ml| ml.start_level > old_stop }

      same_levels.each do |ml|
        ml.update!(stop_level: new_stop)
        rename_multi_level(ml)
      end

      if new_stop < old_stop
        next_level = following.map(&:start_level).min
        start_at(following.select { |ml| ml.start_level == next_level }, new_stop + 1)
        create_level_split(multi_level, new_stop + 1, old_stop, any_age: same_levels.many?) if following.empty?
      else
        consumed, rest = following.partition { |ml| ml.stop_level <= new_stop }
        consumed.each do |ml|
          ml.destroy!
          remove_split_dance(ml.dance)
        end
        start_at(rest.select { |ml| ml.start_level <= new_stop }, new_stop + 1)

        cleanup_if_single_remaining(all_dances)
      end
    end

    def start_at(multi_levels, start_level)
      multi_levels.each do |ml|
        ml.update!(start_level: start_level)
        rename_multi_level(ml)
      end
    end

    # A new split for the levels left over by another
    def create_level_split(multi_level, start_level, stop_level, any_age:)
      original_dance = Dance.find_by(name: multi_level.dance.name, order: 0..) || multi_level.dance
      ages = any_age ? [nil, nil] : [multi_level.start_age, multi_level.stop_age]

      MultiLevel.create!(
        name: format_full_name(multi_level.couple_type, start_level, stop_level, *ages),
        dance: create_split_dance_with_children(original_dance),
        start_level: start_level,
        stop_level: stop_level,
        start_age: ages.first,
        stop_age: ages.last,
        couple_type: multi_level.couple_type
      )
    end

    #
    # AGE SPLIT METHODS
    #

    # Initial age split when no multi_levels exist yet
    def perform_initial_age_split(dance_id, split_age)
      original_dance = Dance.find(dance_id)
      all_ages = Age.order(:id).all

      # Get heats and determine ranges
      heats = Heat.where(dance_id: dance_id).includes(entry: [:level, :age])
      age_ids = heats.map { |h| h.entry.age_id }.uniq.sort
      level_ids = heats.map { |h| h.entry.level_id }.uniq.sort

      return if age_ids.empty?

      min_age = age_ids.min
      max_age = age_ids.max
      min_level = level_ids.min
      max_level = level_ids.max

      return if split_age >= max_age # No split needed

      # Create new dance with multi_children
      new_dance = create_split_dance_with_children(original_dance)

      # Create first multi_level (for ages up to split_age)

      MultiLevel.create!(
        name: format_full_name(nil, min_level, max_level, min_age, split_age),
        dance: original_dance,
        start_level: min_level,
        stop_level: max_level,
        start_age: min_age,
        stop_age: split_age
      )

      # Create second multi_level (for ages after split_age)
      MultiLevel.create!(
        name: format_full_name(nil, min_level, max_level, split_age + 1, max_age),
        dance: new_dance,
        start_level: min_level,
        stop_level: max_level,
        start_age: split_age + 1,
        stop_age: max_age
      )

      # Move heats to new dance
      heats.each do |heat|
        if heat.entry.age_id > split_age
          heat.update_columns(dance_id: new_dance.id)
        end
      end
    end

    # Update an existing age split (shrink or expand)
    def perform_age_split(multi_level_id, new_stop_age)
      multi_level = MultiLevel.find(multi_level_id)
      dance = multi_level.dance
      all_ages = Age.order(:id).all

      # Get all multi_levels in this level group with the same couple_type
      all_dances = Dance.where(name: dance.name)
      level_siblings = MultiLevel.where(dance: all_dances)
        .where(start_level: multi_level.start_level, stop_level: multi_level.stop_level)
        .where(couple_type: multi_level.couple_type)
        .order(:start_age).to_a

      # Get heats for this level range across all dances, filtered by couple_type
      level_heats = Heat.where(dance: all_dances).includes(entry: [:lead, :follow, :level, :age])
        .select { |h| h.entry.level_id >= multi_level.start_level && h.entry.level_id <= multi_level.stop_level }

      # Filter by couple_type if specified
      if multi_level.couple_type.present?
        level_heats = level_heats.select do |h|
          entry_couple_type = determine_couple_type(h.entry)
          case multi_level.couple_type
          when 'Pro-Am'
            ['Amateur Lead', 'Amateur Follow'].include?(entry_couple_type)
          when 'Amateur Couple'
            entry_couple_type == 'Amateur Couple'
          when 'Amateur Lead'
            entry_couple_type == 'Amateur Lead'
          when 'Amateur Follow'
            entry_couple_type == 'Amateur Follow'
          else
            true
          end
        end
      end

      age_ids = level_heats.map { |h| h.entry.age_id }.uniq.sort
      return if age_ids.empty?

      min_age = multi_level.start_age || age_ids.min
      old_stop_age = multi_level.stop_age || age_ids.max

      # No change needed
      return if new_stop_age == old_stop_age || new_stop_age < min_age

      original_dance = Dance.find_by(name: dance.name, order: 0..) || dance

      if new_stop_age < old_stop_age
        # Shrinking - create a new split for the remaining ages
        handle_age_shrink(multi_level, new_stop_age, old_stop_age, min_age, level_siblings, all_ages, original_dance, dance)
      else
        # Expanding - consume later age splits
        handle_age_expand(multi_level, new_stop_age, old_stop_age, min_age, level_siblings, all_ages, all_dances)
      end
    end

    def handle_age_shrink(multi_level, new_stop_age, old_stop_age, min_age, level_siblings, all_ages, original_dance, dance)
      current_index = level_siblings.index(multi_level)

      # Update this multi_level (must set both start_age and stop_age together for validation)
      multi_level.update!(start_age: min_age, stop_age: new_stop_age)
      rename_multi_level(multi_level)

      # Check if there's a next sibling in this level group
      if current_index && current_index < level_siblings.length - 1
        next_sibling = level_siblings[current_index + 1]

        # Adjust next sibling's start_age
        next_sibling.update!(start_age: new_stop_age + 1)
        rename_multi_level(next_sibling)

        # Move heats from current dance to next dance
        Heat.where(dance: dance).includes(entry: [:level, :age]).each do |heat|
          if heat.entry.level_id >= multi_level.start_level &&
             heat.entry.level_id <= multi_level.stop_level &&
             heat.entry.age_id > new_stop_age
            heat.update_columns(dance_id: next_sibling.dance_id)
          end
        end
      else
        # This is the last sibling, need to create a new one
        new_dance = create_split_dance_with_children(original_dance)

        MultiLevel.create!(
          name: format_full_name(multi_level.couple_type, multi_level.start_level, multi_level.stop_level, new_stop_age + 1, old_stop_age),
          dance: new_dance,
          start_level: multi_level.start_level,
          stop_level: multi_level.stop_level,
          start_age: new_stop_age + 1,
          stop_age: old_stop_age,
          couple_type: multi_level.couple_type
        )

        # Move heats to new dance
        Heat.where(dance: dance).includes(entry: [:level, :age]).each do |heat|
          if heat.entry.level_id >= multi_level.start_level &&
             heat.entry.level_id <= multi_level.stop_level &&
             heat.entry.age_id > new_stop_age
            heat.update_columns(dance_id: new_dance.id)
          end
        end
      end
    end

    def handle_age_expand(multi_level, new_stop_age, old_stop_age, min_age, level_siblings, all_ages, all_dances)
      current_index = level_siblings.index(multi_level)
      return unless current_index

      # Update this multi_level's age range (must set both start_age and stop_age together for validation)
      multi_level.update!(start_age: min_age, stop_age: new_stop_age)
      rename_multi_level(multi_level)

      # Process subsequent siblings that fall within the new range
      (current_index + 1...level_siblings.length).each do |idx|
        next_sibling = level_siblings[idx]

        # Move heats from next sibling's dance to current dance if they fall within new stop age
        Heat.where(dance: next_sibling.dance).includes(entry: [:level, :age]).each do |heat|
          if heat.entry.level_id >= multi_level.start_level &&
             heat.entry.level_id <= multi_level.stop_level &&
             heat.entry.age_id <= new_stop_age
            heat.update_columns(dance_id: multi_level.dance_id)
          end
        end

        if next_sibling.stop_age <= new_stop_age
          # This sibling is completely consumed - delete it
          next_dance = next_sibling.dance
          next_sibling.destroy!
          remove_split_dance(next_dance)
        elsif next_sibling.start_age <= new_stop_age
          # Partially consumed - adjust start_age
          next_sibling.update!(start_age: new_stop_age + 1)
          rename_multi_level(next_sibling)
          break
        else
          # Beyond the new range - stop processing
          break
        end
      end

      # Check if we're back to a single age split in this level group (same couple_type)
      remaining_siblings = MultiLevel.where(dance: all_dances)
        .where(start_level: multi_level.start_level, stop_level: multi_level.stop_level)
        .where(couple_type: multi_level.couple_type).to_a

      # unless another split has some of the same levels, and the other ages
      others = MultiLevel.where(dance: all_dances).where.not(id: remaining_siblings).to_a
        .select { |ml| [ml.couple_type, multi_level.couple_type].uniq.one? || ml.couple_type.blank? || multi_level.couple_type.blank? }
      levels = multi_level.start_level..multi_level.stop_level

      if remaining_siblings.length == 1 && others.none? { |ml| splits_overlap?(ml, levels, nil) }
        # Remove age range to indicate no age split
        remaining = remaining_siblings.first
        remaining.update!(start_age: nil, stop_age: nil)
        rename_multi_level(remaining)

        # Check if we're back to a single multi_level overall
        cleanup_if_single_remaining(all_dances)
      end
    end

    #
    # COUPLE TYPE SPLIT METHODS
    #

    # Initial couple split when no multi_levels exist yet
    def perform_initial_couple_split(dance_id, couple_split_type)
      original_dance = Dance.find(dance_id)

      # Get heats and determine ranges
      heats = Heat.where(dance_id: dance_id).includes(entry: [:lead, :follow, :level, :age])

      return if heats.empty?

      split_couple_types = split_couple_types_for(couple_split_type)
      return unless split_couple_types

      heats_by_type = group_heats_by_couple_type(heats, couple_split_type)

      # Only proceed if we have heats in multiple categories
      return if heats_by_type.keys.length < 2

      # Calculate level range per couple type
      level_range_by_type = {}
      heats_by_type.each do |ct, ct_heats|
        level_ids = ct_heats.map { |h| h.entry.level_id }.uniq.sort
        level_range_by_type[ct] = { min: level_ids.min, max: level_ids.max }
      end

      # Create multi_level for first type that has heats
      first_type = split_couple_types.find { |t| heats_by_type[t]&.any? }
      return unless first_type

      first_range = level_range_by_type[first_type]
      level_name = format_level_name_from_ids(first_range[:min], first_range[:max])
      first_name = first_type == 'Pro-Am' ? level_name : "#{first_type} - #{level_name}"

      MultiLevel.create!(
        name: first_name,
        dance: original_dance,
        start_level: first_range[:min],
        stop_level: first_range[:max],
        couple_type: first_type
      )

      # Create multi_levels and dances for other types
      split_couple_types.each do |ct|
        next if ct == first_type
        next unless heats_by_type[ct]&.any?

        ct_range = level_range_by_type[ct]
        ct_level_name = format_level_name_from_ids(ct_range[:min], ct_range[:max])
        ct_name = ct == 'Pro-Am' ? ct_level_name : "#{ct} - #{ct_level_name}"

        new_dance = create_split_dance_with_children(original_dance)

        MultiLevel.create!(
          name: ct_name,
          dance: new_dance,
          start_level: ct_range[:min],
          stop_level: ct_range[:max],
          couple_type: ct
        )

        # Move heats to new dance
        heats_by_type[ct].each do |heat|
          heat.update_columns(dance_id: new_dance.id)
        end
      end
    end

    # Split by couple type within an existing multi_level
    def perform_couple_split(multi_level_id, couple_split_type)
      multi_level = MultiLevel.find(multi_level_id)
      dance = multi_level.dance

      # Get heats for this dance that match this multi_level's criteria
      heats = Heat.where(dance: dance).includes(entry: [:lead, :follow, :level, :age])
        .select { |h| entry_matches_multi_level?(h.entry, multi_level) }

      return if heats.empty?

      split_couple_types = split_couple_types_for(couple_split_type)
      return unless split_couple_types

      original_dance = Dance.find_by(name: dance.name, order: 0..) || dance
      heats_by_type = group_heats_by_couple_type(heats, couple_split_type)

      # Only proceed if we have heats in multiple categories
      return if heats_by_type.keys.length < 2

      # Calculate level range per couple type
      level_range_by_type = {}
      heats_by_type.each do |ct, ct_heats|
        level_ids = ct_heats.map { |h| h.entry.level_id }.uniq.sort
        level_range_by_type[ct] = { min: level_ids.min, max: level_ids.max }
      end

      # Update current multi_level with first couple type that has heats
      first_type = split_couple_types.find { |t| heats_by_type[t]&.any? }
      return unless first_type

      first_range = level_range_by_type[first_type]
      multi_level.update!(
        couple_type: first_type,
        start_level: first_range[:min],
        stop_level: first_range[:max],
        name: format_full_name(first_type, first_range[:min], first_range[:max], multi_level.start_age, multi_level.stop_age)
      )

      # Create new multi_levels and dances for other couple types
      split_couple_types.each do |ct|
        next if ct == first_type  # Skip the first type (already assigned to current multi_level)
        next unless heats_by_type[ct]&.any?

        ct_range = level_range_by_type[ct]
        new_dance = create_split_dance_with_children(original_dance)

        MultiLevel.create!(
          name: format_full_name(ct, ct_range[:min], ct_range[:max], multi_level.start_age, multi_level.stop_age),
          dance: new_dance,
          start_level: ct_range[:min],
          stop_level: ct_range[:max],
          start_age: multi_level.start_age,
          stop_age: multi_level.stop_age,
          couple_type: ct
        )

        # Move heats to new dance
        heats_by_type[ct].each do |heat|
          heat.update_columns(dance_id: new_dance.id)
        end
      end
    end

    # Collapse couple type splits back to a single group
    def perform_couple_collapse(multi_level_id)
      multi_level = MultiLevel.find(multi_level_id)
      return if multi_level.couple_type.blank?

      # Each couple type has the levels that it has couples in, so these may not be the same: take in
      # all that have a level and age in common
      all_dances = Dance.where(name: multi_level.dance.name)
      others = MultiLevel.where(dance: all_dances).where.not(id: multi_level.id).order(:id).to_a
      levels = multi_level.start_level..multi_level.stop_level
      ages = (multi_level.start_age..multi_level.stop_age if multi_level.start_age)

      while (sibling = others.find { |ml| splits_overlap?(ml, levels, ages) })
        others.delete(sibling)
        levels = [levels.begin, sibling.start_level].min..[levels.end, sibling.stop_level].max
        ages = ([ages.begin, sibling.start_age].min..[ages.end, sibling.stop_age].max if ages && sibling.start_age)

        sibling.destroy!
        remove_split_dance(sibling.dance)
      end

      same = levels == (multi_level.start_level..multi_level.stop_level) && ages&.begin == multi_level.start_age && ages&.end == multi_level.stop_age
      multi_level.update!(couple_type: nil, name: base_name_without_couple(multi_level),
        start_level: levels.begin, stop_level: levels.end, start_age: ages&.begin, stop_age: ages&.end)
      rename_multi_level(multi_level) unless same

      # Check if we're back to a single multi_level overall
      cleanup_if_single_remaining(all_dances, check_age_range: true)
    end

    def splits_overlap?(ml, levels, ages)
      levels.overlap?(ml.start_level..ml.stop_level) &&
        (ages.nil? || ml.start_age.nil? || ages.overlap?(ml.start_age..ml.stop_age))
    end

    # Heats that aren't in exactly one split, for a competition that has them
    def misplaced_heats(dance_name)
      all_dances = Dance.where(name: dance_name)
      multi_levels = MultiLevel.where(dance: all_dances).to_a
      return [] if multi_levels.empty?

      Heat.where(dance: all_dances).includes(entry: [:lead, :follow]).to_a.reject do |heat|
        multi_levels.one? { |ml| entry_matches_multi_level?(heat.entry, ml) }
      end
    end
end
