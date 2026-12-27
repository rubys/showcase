class Category < ApplicationRecord
  normalizes :name, with: -> name { name.strip }

  # Rails 8.0 compatible ordering scope
  scope :ordered, -> { order(arel_table[:order]) }

  before_destroy :delete_owned_dances

  has_many :open_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :open_category_id
  has_many :closed_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :closed_category_id
  has_many :solo_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :solo_category_id
  has_many :routine_dances, dependent: :nullify,
    class_name: 'Solo', foreign_key: :category_override_id
  has_many :multi_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :multi_category_id

  has_many :pro_open_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :pro_open_category_id
  has_many :pro_closed_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :pro_closed_category_id
  has_many :pro_solo_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :pro_solo_category_id
  has_many :pro_multi_dances, dependent: :nullify,
    class_name: 'Dance', foreign_key: :pro_multi_category_id

  has_many :extensions, dependent: :destroy,
    class_name: 'CatExtension'

  validates :name, presence: true, uniqueness: { unless: :is_spacer? }
  validates :order, presence: true, uniqueness: true

  def part
    nil
  end

  def base_category
    self
  end

  # A category of routines has its own copies of dances, which go when it does.  Their heats don't:
  # those go back to the dances they're copies of.
  def delete_owned_dances
    return unless routines? and Event.current.agenda_based_entries?

    copies = [open_dances, closed_dances, solo_dances, multi_dances,
      pro_open_dances, pro_closed_dances, pro_solo_dances, pro_multi_dances].
      flat_map {|dances| dances.where(order: ...0, heat_length: nil).to_a}.uniq

    copies.each do |copy|
      dance = Dance.find_by(name: copy.name, order: 0...)

      if dance
        copy.heats.update_all(dance_id: dance.id)
        Solo.where(combo_dance_id: copy.id).update_all(combo_dance_id: dance.id)
      elsif copy.heats.any?
        next
      end

      copy.reload.destroy!
    end
  end

  def heats
    if split.blank?
      nil
    else
      split.split(/[, ]+/).first.to_i
    end
  end

  def is_spacer?
    Dance.where(
      'open_category_id = :id OR closed_category_id = :id OR solo_category_id = :id OR ' \
      'multi_category_id = :id OR pro_open_category_id = :id OR pro_closed_category_id = :id OR ' \
      'pro_solo_category_id = :id OR pro_multi_category_id = :id',
      id: id
    ).none? && Solo.where(category_override_id: id).none?
  end
end
