// Passes for guests, eight to a sheet, to cut apart. The data is from ListHelper.
#import "common.typ": *
#show: printed.with("Guest passes")
#set page(margin: 0pt)

#let pass(person) = grid.cell(stroke: (dash: "dashed", paint: faint, thickness: 0.6pt), inset: 0.25in, stack(spacing: 12pt, ..(
  fitted(3.6in, 26pt, weight: "bold", person.name),
  if person.package != none { fitted(3.6in, 15pt, person.package) },
  fitted(3.6in, 13pt, fill: muted, data.event),
  if data.date != none { fitted(3.6in, 10pt, fill: muted, data.date) },
).filter(it => it != none)))

#data.people.chunks(8).map(sheet => grid(columns: (50%, 50%), rows: (25%,) * 4, align: center + horizon, ..sheet.map(pass))).join(pagebreak())
#if data.people.len() == 0 { align(center + horizon, text(15pt, "There are no guests yet.")) }
