module HeatsHelper
  # What a section of the agenda is called in links and ids
  def section_slug(name)
    name.downcase.gsub(/[^\w]+/, '-')
  end
end
