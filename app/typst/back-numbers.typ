// What dancers wear on their backs, one to a sheet. The data is from people/back_numbers.typst.ruby.
#import "common.typ": *
#show: printed.with("Back numbers")
#set page(width: 8.5in, height: 6.5in, margin: 0pt)

#let sheet(person) = grid(
  columns: 100%, rows: (25%, 50%, 25%), align: center + horizon,
  grid.cell(fill: if person.professional { rgb("#0000ff") } else { rgb("#ff0000") },
    image("arthur-murray-dance-studio.png", height: 1.3in, alt: "Arthur Murray Dance Centers")),
  fitted(7.7in, 3.25in, weight: "bold", str(person.back)),
  fitted(7.7in, 0.65in, person.name),
)

#data.people.map(sheet).join(pagebreak())
#if data.people.len() == 0 { align(center + horizon, text(20pt, "No back numbers have been assigned.")) }
