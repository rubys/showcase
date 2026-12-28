// What all the printed pages share: paper, type, the event's heading, and page numbers.

#let data = json("data.json")

#let muted = rgb("#475569")
#let faint = rgb("#cbd5e1")
#let shade = rgb("#f1f5f9")

#let papers = (letter: "us-letter", legal: "us-legal", tabloid: "us-tabloid", ledger: "us-tabloid")
#let paper = {
  let name = lower(data.paper)
  let name = papers.at(name, default: name)
  if name in ("us-letter", "us-legal", "us-tabloid", "a0", "a1", "a2", "a3", "a4", "a5", "a6") { name } else { "us-letter" }
}

// Every printed page starts with `#show: printed.with("Invoice")`.
#let printed(title, body) = {
  set document(title: title + " - " + data.event, date: none)
  set page(paper: paper, margin: (x: 0.6in, top: 0.6in, bottom: 0.7in))
  set text(font: "Inter", size: 9pt * data.scale)
  set par(leading: 0.5em)
  set table(stroke: none, inset: (x: 5pt, y: 3pt))
  show heading.where(level: 1): set text(1.8em)
  show heading.where(level: 2): set text(1.15em)
  show heading: set block(above: 0pt, below: 0pt)
  body
}

// The event's name, place and date, beside its logo.
#let masthead = block(width: 100%, below: 1.6em, grid(
  columns: (1fr, auto), column-gutter: 1em, align: (left + horizon, right + horizon),
  {
    text(1.25em, weight: "bold", data.event)
    for line in data.location { linebreak(); text(fill: muted, line) }
    if data.date != none { linebreak(); text(fill: muted, data.date) }
  },
  if "logo" in data { image(data.logo, height: 3.6em, alt: "") },
))

// Pages numbered from one, for a part that's handed out on its own.
// `number`: which part this is, counting from zero. `continued`: what to say at
// the top of its second page and later.
#let part(number, name, continued: none, body) = {
  set page(header: if continued != none {
    context if query(<part-start>).at(number).location().page() != here().page() { text(1.1em, weight: "bold", continued) }
  }, footer: context {
    let last = query(<part-end>).at(number)
    set text(0.85em, fill: muted)
    grid(columns: (1fr, auto),
      name + " · " + data.event,
      [Page #counter(page).display() of #counter(page).at(last.location()).first()])
  })
  counter(page).update(1)
  [#metadata(none)<part-start>]
  body
  [#metadata(none)<part-end>]
}

// A long name can go onto another line after a comma or slash without a space.
#let breakable(name) = if name.len() > 18 { name.replace(regex("[,/]"), it => it.text + "\u{200b}") } else { name }

// On one line of this width, smaller if that's what it takes.
#let fitted(width, size, ..style, body) = context {
  let sized(size) = text(size, ..style, box(body))
  let needed = measure(sized(size)).width
  sized(if needed > width { size * (width / needed) } else { size })
}

// A table's heading, and its totals.
#let head(..cells) = table.header(..cells.pos().map(cell => table.cell(
  inset: (x: 5pt, top: 3pt, bottom: 5pt), stroke: (bottom: 0.6pt + muted), text(fill: muted, weight: "bold", 0.9em, cell))))
#let foot(..cells) = cells.pos().map(cell => table.cell(
  inset: (x: 5pt, y: 5pt), fill: white, stroke: (top: 0.6pt + muted), strong(cell)))
#let striped = (_, y) => if y > 0 and calc.even(y) { shade }

// What a list is, and of which event.
#let titled(name) = block(width: 100%, below: 1.6em, grid(
  columns: (1fr, auto), column-gutter: 1em, align: (left + horizon, right + horizon),
  {
    heading(level: 1, name)
    block(above: 0.9em, text(fill: muted, (data.event, data.date).filter(it => it != none).join(" · ")))
  },
  if "logo" in data { image(data.logo, height: 3.2em, alt: "") },
))

// A box in a list, on one page unless it's long.
#let card(long: false, body) = block(width: 100%, breakable: long, above: 0pt, below: 0.8em, inset: 7pt, radius: 3pt, stroke: 0.5pt + faint, body)

// A name at the start of a line, and something about it at the end.
#let beside(name, about) = grid(columns: (1fr, auto), column-gutter: 0.6em, name, if about != none { text(0.9em, fill: muted, about) })
