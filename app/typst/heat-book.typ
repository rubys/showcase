// The master, judge and emcee heat books. The data is from HeatBookHelper.
#import "common.typ": *
#let judging = data.kind == "judge"
#let title = (master: "Heat book", judge: "Judge heat book", emcee: "Emcee heat book").at(data.kind)
#show: printed.with(title)
#set text(1.1em) if data.kind == "emcee"

// Where the heats on this page and later start. Halving the list each time, as
// looking at every heat for every page takes gigabytes for a big event.
#let first-from(heats, page) = {
  let (low, high) = (0, heats.len())
  while low < high {
    let middle = calc.quo(low + high, 2)
    if heats.at(middle).location().page() < page { low = middle + 1 } else { high = middle }
  }
  low
}

// Room on the left for holes; which heats are on the page, to find one quickly.
#set page(
  margin: (left: 0.75in, right: 0.5in, top: 0.75in, bottom: 0.65in),
  header: context {
    let page = here().page()
    let heats = query(<heat>)
    let start = first-from(heats, page)
    let end = first-from(heats, page + 1)
    // the rest of a heat that started on an earlier page
    if start == end { start = calc.max(0, start - 1) }
    let numbers = heats.slice(start, end).map(it => it.value)
    if numbers.len() > 0 and page > 1 {
      let (first, last) = (numbers.first(), numbers.last())
      grid(columns: (1fr, auto), text(fill: muted, first.category),
        text(1.2em, weight: "bold", if first.number == last.number [Heat #first.number] else [Heats #first.number–#last.number]))
    }
  },
  footer: context {
    set text(0.85em, fill: muted)
    grid(columns: (1fr, auto), (title, data.judge, data.event).filter(it => it != none).join(" · "),
      [Page #counter(page).display() of #counter(page).final().first()])
  })

#let heading-font = body => if data.heading_font != none { text(font: (data.heading_font, "Inter"), body) } else { body }

// --- the first page

#let cover = {
  if data.judge != none { block(below: 1.2em, heading(level: 1, heading-font(data.judge))) }
  heading-font(masthead)
  block(below: 1em, heading(level: 1, if data.judge != none { "Agenda" } else { title }))

  let days = data.agenda.any(it => it.day != none)
  let times = data.agenda.any(it => it.start != none)
  table(
    columns: (1fr, auto, auto) + if days { (auto,) } + if times { (auto,) },
    align: (left, right, right) + if days { (left,) } + if times { (right,) },
    fill: striped,
    head(..("Category", "Heats", "Page") + if days { ("Day",) } + if times { ("Time",) }),
    ..data.agenda.map(it => {
      let heats = if it.first in (none, "") { "" } else if it.first == it.last { it.first } else { it.first + "–" + it.last }
      let page = context {
        let there = query(<category>).filter(found => found.value == it.id)
        if there.len() > 0 { link(there.first().location(), str(counter(page).at(there.first().location()).first())) }
      }
      (it.name, heats, page) + if days { (it.day,) } + if times { (if it.start != none { it.start + " – " + it.finish },) }
    }).flatten().map(cell => if cell == none { "" } else { cell }),
  )
}

// --- what a judge marks

#let mark(short, long) = box(width: 100%, stroke: 0.5pt + luma(150), radius: 3pt, inset: (x: 2pt, y: 3pt),
  align(center, { text(weight: "bold", short); if long != none { linebreak(); text(0.7em, long) } }))
#let marks(columns, list) = grid(columns: columns, gutter: 3pt, ..list.map(((short, long)) => mark(short, long)))

#let techniques = (("DF", "Dance Frame"), ("T", "Timing"), ("LF", "Lead/Follow"), ("CM", "Cuban Motion"), ("RF", "Rise & Fall"),
  ("FW", "Footwork"), ("B", "Balance"), ("AS", "Arm Styling"), ("CB", "Contra-Body"), ("FC", "Floor Craft"))
#let basics = (("F", "Frame"), ("P", "Posture"), ("FW", "Footwork"), ("LF", "Lead/Follow"), ("T", "Timing"), ("S", "Styling"))
#let overall = ("&": ("1", "2", "3", "4", "5"), "@": ("B", "S", "G", "GH"))

#let labeled(name, body) = grid(columns: (5.5em, 1fr), align: horizon, text(0.9em, fill: muted, name), body)
#let feedback(scoring) = if scoring == "+" {
  grid(columns: (1fr, 1fr), column-gutter: 10pt,
    { text(0.9em, fill: muted, "Good"); v(3pt, weak: true); marks((1fr,) * 5, techniques) },
    { text(0.9em, fill: muted, "Needs work"); v(3pt, weak: true); marks((1fr,) * 5, techniques) })
} else if scoring in overall {
  let list = overall.at(scoring)
  stack(spacing: 4pt,
    labeled("Overall", marks((1fr,) * list.len(), list.map(it => (it, none)))),
    labeled("Good", marks((1fr,) * 6, basics)),
    labeled("Needs work", marks((1fr,) * 6, basics)))
}

// --- heats

#let people(list) = list.map(it => if it.again { underline(it.name) } else { it.name }).join(linebreak())
#let faded(row, cell) = if row.scratched { strike(text(fill: muted, cell)) } else { cell }

#let back(row) = if row.back == none { "" } else { strong(row.back) }

// What's in a row, for a table with these columns.
#let cells(row) = ({ row.dance; if none not in (row.dance, row.back) { " " }; back(row) }, people(row.one), people(row.two), row.level, row.studio)
#let widths(rows) = (
  if rows.any(row => row.dance != none) { 1fr } else { 2.4em }, 1fr, 1fr, auto,
  if rows.any(row => row.studio.len() > 14) { 0.8fr } else { auto },
)

#let room(room, narrow) = {
  if room.room != none { block(above: 0pt, below: 0.4em, text(0.9em, fill: muted, weight: "bold", "Ballroom " + room.room)) }
  for group in room.groups {
    if group.name != none { block(above: 0.6em, below: 0.3em, inset: (x: 3pt), strong(group.name)) }
    table(columns: widths(group.rows), inset: (x: 2.2pt, y: 2.2pt), fill: (_, y) => if calc.odd(y) { shade },
      ..group.rows.map(row => cells(row).map(cell => faded(row, cell))).flatten())
  }
}

// One couple, with what a judge writes.
#let judged(row, scoring) = block(breakable: false, width: 100%, above: 0.9em, below: 0pt, {
  grid(columns: (if row.dance != none { 1fr } else { 2.6em }, 1fr, 1fr, 6em, 0.8fr, 5.5em), column-gutter: 5pt, align: bottom,
    ..cells(row).map(cell => faded(row, cell)), box(width: 100%, height: 1.7em, stroke: (bottom: 0.8pt)))
  if scoring in ("+", "&", "@") { block(above: 0.6em, feedback(scoring)) }
  if data.comments or (row.judge not in (none, "")) {
    block(above: 0.6em, grid(columns: (1fr, if row.judge != none { 4em } else { 0pt }), column-gutter: 8pt, align: horizon,
      if data.comments { box(width: 100%, height: 0.75in, stroke: 0.6pt + luma(150), radius: 4pt, inset: 4pt, text(0.8em, fill: muted, "Comments")) },
      if row.judge not in (none, "") { text(1.8em, row.judge) }))
  }
})

#let heat(heat, category) = {
  let length = heat.rooms.map(room => room.groups.map(group => group.rows.len()).sum()).sum()
  // a heat stays on one page, unless it's too long for one
  let long = length > 45 or (judging and (data.comments or heat.scoring in ("+", "&", "@")))
  block(breakable: long, width: 100%, above: 0.8em, below: 0pt, inset: (top: 0.6em), stroke: (top: 0.6pt + luma(150)), {
    [#metadata((number: heat.number, category: category))<heat>]
    if heat.title != none {
      block(below: 0.6em, sticky: true, {
        let name = heading(level: 2, "Heat " + heat.number + ": " + heat.title)
        grid(columns: (auto, 1fr, auto), column-gutter: 0.8em, align: bottom, if heat.scratched { strike(name) } else { name },
          if heat.time != none { text(fill: muted, heat.time) },
          if data.kind != "master" { text(fill: muted, heat.count) })
      })
    }
    if judging {
      for room in heat.rooms {
        if room.room != none { block(above: 0.8em, below: 0pt, sticky: true, text(0.9em, fill: muted, weight: "bold", "Ballroom " + room.room)) }
        for group in room.groups {
          if group.name != none { block(above: 0.8em, below: 0pt, sticky: true, strong(group.name)) }
          for row in group.rows { judged(row, heat.scoring) }
        }
      }
    } else if data.kind == "master" and heat.rooms.len() > 1 {
      set text(0.8em)
      grid(columns: (1fr, 1fr), gutter: 10pt, ..heat.rooms.map(it => room(it, true)))
    } else {
      for it in heat.rooms { block(above: 0.8em, room(it, false)) }
    }
  })
}

// --- the forms for scoring a solo, a page each

#let line(name, value) = grid(columns: (auto, 1fr), column-gutter: 6pt, strong(name), value)

#let solo-comments(number, solo) = {
  set text(1.3em)
  align(center, heading-font({
    text(1.8em, weight: "bold", data.event)
    for it in data.theme { linebreak(); text(1.2em, it) }
    if data.date != none { linebreak(); data.date }
  }))
  v(1em)
  grid(columns: (1fr, auto), row-gutter: 0.9em, [*Level:* #solo.level], [*Studio:* #solo.studio],
    grid.cell(colspan: 2, line("Names:", solo.names)), grid.cell(colspan: 2, line("Dance:", solo.dance)))
  v(1.2em)
  strong("Comments:")
  block(height: 1fr, width: 100%, layout(size => {
    let gap = 0.38in
    for _ in range(calc.floor(size.height / gap)) { block(above: 0pt, below: 0pt, height: gap, width: 100%, stroke: (bottom: 0.6pt)) }
  }))
  v(1.5em)
  grid(columns: (3in, 1fr, auto), align: (left + bottom, left, right + horizon),
    { block(width: 100%, below: 0.5em, inset: (bottom: 3pt), stroke: (bottom: 0.6pt), if data.judge != none { data.judge } else { sym.space.nobreak }); strong("Adjudicator") }, [],
    grid(columns: 2, column-gutter: 8pt, align: horizon, strong("Score:"), box(width: 1in, height: 0.75in, stroke: 1.5pt)))
}

#let solo-parts(number, solo) = {
  set text(1.25em)
  align(center, {
    image("arthur-murray-logo-wide.png", width: 4.6in, alt: "Arthur Murray")
    text(2em, data.event)
    block(width: 100%, inset: (y: 8pt), stroke: (y: 1.5pt), strong("ROUTINE SCORING SHEET"))
  })
  let filled(name, value) = grid(columns: (5em, 1fr), name, box(width: 100%, inset: (left: 8pt, bottom: 3pt), stroke: (bottom: 0.6pt), value))
  grid(columns: (1fr, 1fr), column-gutter: 14pt, row-gutter: 12pt,
    filled("Date:", data.date), filled("Student:", solo.student), filled("Studio:", solo.student_studio),
    filled("Standard:", solo.level), filled("Teacher:", solo.teacher), filled("Dance:", solo.dance))
  block(width: 100%, above: 1.4em, inset: (y: 10pt), stroke: (y: 1.5pt), stack(spacing: 14pt, ..(
    "Technique (Footwork, Movement & Control)", "Execution (Physical Skill & General Performance)",
    "Poise (Poise, Posture, Hold & Self-Confidence)", "Showmanship (Entrance, Exit, Style, Personality & Appeal)",
  ).map(name => grid(columns: (1fr, auto, 1in), column-gutter: 6pt, align: bottom, name, "Value (25 points)", box(width: 100%, height: 1em, stroke: (bottom: 0.6pt))))))
  align(center, strong("COMMENTS"))
  v(1fr)
  align(right, box(width: 3in, inset: (top: 4pt), stroke: (top: 0.6pt), align(center, if data.judge != none { data.judge + ", Adjudicator" } else { "Adjudicator" })))
}

#let solo(heat, category) = {
  pagebreak(weak: true)
  [#metadata((number: heat.number, category: category))<heat>]
  if data.solo_scoring == "1" { solo-comments(heat.number, heat.solo) } else { solo-parts(heat.number, heat.solo) }
  pagebreak(weak: true)
}

#cover
#pagebreak()
#for category in data.categories {
  let forms = category.heats.all(it => "solo" in it)
  if forms { pagebreak(weak: true) }
  [#metadata(category.id)<category>]
  if not forms { block(above: 2em, below: 1em, sticky: true, heading(level: 1, category.name)) }
  for it in category.heats { if "solo" in it { solo(it, category.name) } else { heat(it, category.name) } }
}
