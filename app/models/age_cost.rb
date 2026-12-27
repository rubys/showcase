class AgeCost < ApplicationRecord
  belongs_to :age

  # The price for a category of heat, if this age has one of its own
  def for(category)
    case category
    when 'Solo' then solo_cost
    when 'Multi' then multi_cost
    else heat_cost
    end
  end
end
