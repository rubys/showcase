// Score sheets, for students. The data is from ScoreSheetHelper.
#import "common.typ": *
#show: printed.with("Scores")
#set page(margin: (x: 0.5in, top: 0.6in, bottom: 0.7in))
#set text(0.95em)

#let rule = 0.4pt + faint
#let title(name) = block(above: 2em, below: 0.7em, sticky: true, heading(level: 2, name))

// "Goooood" can be longer than a line.
#let splittable(text) = text.replace(regex("\\S{40}"), it => it.text + "\u{200b}")

// Without a break in "Lead/Follow".
#let skills(list) = list.map(skill => box(skill)).join(", ")

// Every heat, with a line for each judge who gave feedback, and what they wrote below.
#let heats(list) = {
  let scored = list.any(heat => heat.lines.any(line => line.score != ""))
  let feedback = list.any(heat => heat.lines.any(line => line.good.len() + line.bad.len() > 0))
  let titles = ("Heat", "Dance", "Partner", "Level", ..if scored { ("Score",) }, ..if feedback { ("Great job with", "Needs work on") })
  let widths = (auto, if feedback { 1.1fr } else { 1.4fr }, if feedback { 1fr } else { 1.4fr }, auto, ..if scored { (auto,) }, ..if feedback { (1.1fr, 1.1fr) })
  let aligns = (right, left, left, left, ..if scored { (left,) }, ..if feedback { (left, left) })

  let cells = ()
  for heat in list {
    let last = heat.notes.len() == 0
    let count = heat.lines.len()
    let line(end) = if end { (bottom: rule) } else { none }
    // a heat stays on one page
    cells.push(table.cell(rowspan: count + heat.notes.len(), breakable: false, stroke: line(true), heat.number))
    for cell in (heat.type + " " + breakable(heat.dance), heat.who.join(", "), heat.level) {
      cells.push(table.cell(rowspan: count, stroke: line(last), cell))
    }
    for (index, row) in heat.lines.enumerate() {
      let end = last and index == count - 1
      if scored { cells.push(table.cell(stroke: line(end), strong(row.score))) }
      if feedback {
        cells.push(table.cell(stroke: line(end), skills(row.good)))
        cells.push(table.cell(stroke: line(end), fill: if row.bad.len() > 0 { shade }, skills(row.bad)))
      }
    }
    for (index, note) in heat.notes.enumerate() {
      let end = index == heat.notes.len() - 1
      cells.push(table.cell(colspan: titles.len() - 1, stroke: line(end), inset: (left: 12pt, top: 1.5pt), text(fill: muted, splittable(note))))
    }
  }
  table(columns: widths, align: aligns, head(..titles), ..cells)
}

// A category that's scored as a whole.
#let category(one) = block(width: 100%, above: 1.4em, breakable: false, stroke: (top: 0.6pt + muted), inset: (top: 0.7em), {
  grid(columns: (1fr, auto), column-gutter: 1em,
    heading(level: 2, one.name),
    if one.overall != none { text(1.15em, weight: "bold", "Overall: " + one.overall) })
  block(above: 0.7em, text(fill: muted, ("Judge: " + one.judge, one.dances.join(", ")).filter(it => it != none).join(" · ")))
  let part(name, list) = {
    strong(name)
    for skill in list { linebreak(); skill }
  }
  block(above: 0.9em, grid(columns: (1fr, 1fr, 1fr), column-gutter: 1em,
    part("Excellent", one.excellent), part("Good", one.good), part("Needs work", one.needs)))
  if one.comments != none { block(above: 0.9em, splittable(one.comments)) }
})

#let rankings(list) = block(above: 1.6em, breakable: false, {
  title("Final results")
  table(columns: (auto, 1.2fr, 1fr, 1.4fr, auto), align: (right, left, left, left, center),
    head("Heat", "Dance", "Partner", "Each dance", "Place"),
    ..list.map(one => (one.number, breakable(one.dance), one.who.join(", "), one.results.join(", "), strong(one.rank))).flatten())
})

#let sheet(one) = {
  block(width: 100%, below: 1em, {
    heading(level: 1, one.name)
    block(above: 0.9em, text(fill: muted, (one.studio, data.event, data.date).filter(it => it != none).join(" · ")))
  })
  if one.rankings.len() > 0 { rankings(one.rankings) }
  if one.heats.len() > 0 {
    if one.rankings.len() > 0 { title("All heats") }
    heats(one.heats)
  }
  for one in one.categories { category(one) }
}

#if data.sheets.len() == 0 [No scores are entered yet for this event.]
#for (index, one) in data.sheets.enumerate() { part(index, one.name, continued: one.name, sheet(one)) }
