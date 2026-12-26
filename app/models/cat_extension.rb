class CatExtension < ApplicationRecord
  belongs_to :category

  def name
    "#{category.name} - Part #{part}"
  end

  def ballrooms
    category.ballrooms
  end

  def cost_override
    category.cost_override
  end

  def pro
    category.pro
  end

  def routines
    category.routines
  end

  def use_category_scoring
    category.use_category_scoring
  end

  def locked
    category.locked
  end
  
  def base_category
    category
  end

  def routines?
    category.routines?
  end
end
