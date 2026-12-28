typst_bundle 'labels', { people: @people.map { |person|
  staff = person.studio_id == 0
  { name: person.display_name, studio: person.studio&.name, back: (person.back unless staff), staff: (person.type if staff) }
} }
