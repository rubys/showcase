// Heat sheets for people and for studios. The data is from HeatSheetHelper.
#import "common.typ": *
#show: printed.with("Heat sheets")
#set page(margin: (x: 0.5in, top: 0.6in, bottom: 0.7in))

// Heats by day. In two columns where there are many, or else in larger type.
#let heats(section, kind, narrow, tight) = {
  let who = if kind == "studio" { ("Lead", "Follow") } else if section.title == none { ("Partner",) } else { ("Students",) }
  let titles = (if data.times { ("Time",) }, ("Heat",), who, ("Dance", "Type", "Level")).filter(it => it != none).flatten()
  // a dance with a long name shares the room there is with the names of people
  let long = section.days.any(day => day.rows.any(row => row.dance.len() > 18))
  let widths = (if data.times { (auto,) }, (auto,), who.map(_ => 1fr), (if long { 1fr } else { auto }, auto, auto)).filter(it => it != none).flatten()
  let aligns = (if data.times { (right,) }, (right,), who.map(_ => left), (left, left, left)).filter(it => it != none).flatten()

  set table(inset: (x: if narrow { 2.5pt } else { 5pt }, y: if tight { 2.4pt } else { 3.2pt }))
  let cells = ()
  for (index, day) in section.days.enumerate() {
    if day.day != none {
      cells.push(table.cell(colspan: titles.len(), align: left, inset: (x: 2.5pt, top: if index > 0 { 9pt } else { 5pt }, bottom: 3pt), strong(day.day)))
    }
    for row in day.rows {
      let names = if kind == "studio" { row.who } else { (row.who.join(", "),) }
      let line = (
        if data.times { (row.time,) },
        (row.number + if row.room != none { " " + row.room },), names, (breakable(row.dance), row.type, row.level),
      ).filter(it => it != none).flatten()
      cells += if row.scratched { line.map(cell => strike(text(fill: muted, cell))) } else { line }
    }
  }

  // styling the whole table takes far less memory than styling its cells
  table(columns: widths, align: aligns, fill: striped, head(..titles), ..cells)
  if section.totals != "" { block(above: 0.8em, inset: (x: 2.5pt), strong("Total: " + section.totals)) }
}

#let rows-of(sheet) = sheet.sections.map(section => section.days.map(day => day.rows.len()).sum(default: 0)).sum(default: 0)

#let sheet(sheet) = {
  block(width: 100%, below: 1em, grid(
    columns: (1fr, auto), align: (left + bottom, right + bottom), row-gutter: 0.9em,
    heading(level: 1, sheet.name),
    if sheet.back != none { text(1.8em, weight: "bold", "#" + sheet.back) },
    text(fill: muted, (sheet.studio, data.event, data.date).filter(it => it != none).join(" · ")),
  ))

  let rows = rows-of(sheet)
  let tight = rows > 44
  let narrow = tight and sheet.kind == "person"
  let body = for section in sheet.sections {
    if section.title != none { block(above: 1.6em, below: 0.6em, heading(level: 2, section.title)) }
    heats(section, sheet.kind, narrow, tight)
  }

  if narrow { set text(0.89em); columns(2, gutter: 0.2in, body) } else { body }
}

#if data.sheets.len() == 0 [No heats are scheduled yet for this event.]

// A large event's are made a part at a time by the print server, with about as many heats in each.
#let sheets = if "part" in sys.inputs {
  let total = data.sheets.map(rows-of).sum(default: 0)
  let before = 0
  let mine = ()
  for one in data.sheets {
    let rows = rows-of(one)
    // whichever part the middle of it is in
    if calc.min(calc.floor((before + rows / 2) * data.parts / calc.max(total, 1)) + 1, data.parts) == int(sys.inputs.part) { mine.push(one) }
    before += rows
  }
  mine
} else { data.sheets }

#for (index, one) in sheets.enumerate() {
  part(index, one.name, continued: one.name + if one.back != none { " #" + one.back }, sheet(one))
}
