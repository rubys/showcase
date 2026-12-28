// Who sits where, by table. The data is from ListHelper.
#import "common.typ": *
#show: printed.with("Table list")

#let people(studio) = {
  block(above: 0.8em, below: 0.4em, sticky: true, strong(studio.name))
  for person in studio.people { block(above: 0.4em, below: 0.4em, inset: (left: 0.6em), beside(person.name, person.type)) }
}

#let table-card(one) = {
  let count = one.studios.map(studio => studio.people.len()).sum(default: 0)
  card(long: count > 40, {
    grid(columns: (1fr, auto), align: (left + bottom, right + bottom),
      heading(level: 2, "Table " + str(one.number)),
      text(0.9em, fill: muted, (if count == 1 { "1 person" } else { str(count) + " people" }, one.position).filter(it => it != none).join(" · ")))
    if count == 0 { block(above: 0.8em, text(fill: muted, "Nobody is at this table.")) }
    for studio in one.studios { people(studio) }
  })
}

#let listed(list) = {
  titled("Tables: " + list.title)
  if list.issues.len() > 0 {
    card(long: true, {
      heading(level: 2, "To check")
      for issue in list.issues { block(above: 0.7em, issue) }
    })
  }
  if list.waiting.len() > 0 {
    card(long: true, {
      heading(level: 2, "Without a table")
      for studio in list.waiting {
        block(above: 0.7em, [*#studio.name*: #studio.people.map(person => person.name + " (" + person.type + ")").join(", ")])
      }
    })
  }
  columns(2, gutter: 0.8em, list.tables.map(table-card).join())
}

#if data.lists.len() == 0 { titled("Tables"); [There are no tables yet.] }
#for (index, list) in data.lists.enumerate() { part(index, "Tables: " + list.title, listed(list)) }
