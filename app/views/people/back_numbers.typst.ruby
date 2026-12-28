typst_bundle 'back-numbers', { people: @people.map { |person|
  { back: person.back, name: person.display_name, professional: person.type == 'Professional' }
} }, images: [Rails.root.join('app/assets/images/arthur-murray-dance-studio.png')]
