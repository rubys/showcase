// What to play, for the DJ. The data is from ListHelper.
#import "common.typ": *
#show: printed.with("DJ dance list")
#set text(1.15em)

#part(0, "DJ dance list", {
  titled("DJ dance list")
  if data.sections.len() == 0 [No heats are scheduled yet for this event.]
  for section in data.sections {
    if section.title != none or data.sections.len() > 1 {
      block(above: 1.6em, below: 0.6em, sticky: true, heading(level: 2, if section.title != none { section.title } else { "Uncategorized" }))
    }
    let last = none
    let cells = ()
    for row in section.rows {
      cells.push(if row.number != last { if row.number.len() > 5 { fitted(28pt, 10pt, weight: "bold", row.number) } else { strong(row.number) } })
      last = row.number
      cells.push({
        strong(row.play)
        if row.song != none { linebreak(); row.song }
      })
      cells.push((row.part, if row.of == none { row.kind }, row.of).filter(it => it != none).join(" · "))
    }
    table(columns: (3.5em, 1fr, 1fr), align: (right, left, left), stroke: (bottom: 0.4pt + faint), ..cells)
  }
})
