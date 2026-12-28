// Which tables each studio has. The data is from ListHelper.
#import "common.typ": *
#show: printed.with("Tables by studio")

#let studio-card(studio) = {
  let count = studio.tables.map(at => at.people.len()).sum(default: 0)
  card(long: count > 40, {
    grid(columns: (1fr, auto), align: (left + bottom, right + bottom),
      heading(level: 2, studio.name),
      text(0.9em, fill: muted, if count == 1 { "1 person" } else { str(count) + " people" }))
    for at in studio.tables {
      block(above: 0.9em, below: 0.4em, sticky: true, beside(strong("Table " + str(at.number)), at.position))
      for person in at.people { block(above: 0.4em, below: 0.4em, inset: (left: 0.6em), beside(person.name, person.type)) }
    }
  })
}

#let listed(list) = {
  titled("Tables by studio: " + list.title)
  table(columns: (auto, 1fr), align: (right, left), fill: striped, head("Table", "Studios"),
    ..list.tables.map(one => (strong(str(one.number)), one.studios.join(", "))).flatten())
  v(1em)
  columns(2, gutter: 0.8em, list.studios.map(studio-card).join())
}

#if data.lists.len() == 0 { titled("Tables by studio"); [Nobody has a table yet.] }
#for (index, list) in data.lists.enumerate() { part(index, "Tables by studio: " + list.title, listed(list)) }
