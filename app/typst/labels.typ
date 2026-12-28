// A label for everybody, one to a card. The data is from people/labels.typst.ruby.
#import "common.typ": *
#show: printed.with("Labels")
#set page(width: 6in, height: 4in, margin: (x: 0.3in, y: 0.2in))
#set align(center)

#let label(person) = grid(
  columns: 100%, rows: (1.65in, 1.9in), align: (_, y) => if y == 0 { center + top } else { center + horizon },
  {
    if "logo" in data { image(data.logo, width: 1.17in, height: 1.17in, fit: "contain", alt: "") }
    block(above: 6pt, below: 0pt, fitted(5.4in, 15pt, data.event))
    if data.date != none { block(above: 6pt, below: 0pt, text(12pt, data.date)) }
  },
  stack(spacing: 14pt, ..(
    fitted(5.4in, 38pt, weight: "bold", person.name),
    if person.studio != none { fitted(5.4in, 18pt, person.studio) },
    if person.back != none { text(27pt, weight: "bold", str(person.back)) },
    if person.staff != none { text(15pt, person.staff) },
  ).filter(it => it != none)),
)

#data.people.map(label).join(pagebreak())
#if data.people.len() == 0 { align(horizon, text(15pt, "There's nobody to make labels for.")) }
