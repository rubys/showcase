// Invoices for studios, instructors and students. The data is from InvoiceHelper.
#import "common.typ": *
#show: printed.with("Invoice")

#let summary = data.at("summary", default: none)

// What's to be paid, by person.
#let people(people) = {
  let bought = people.rows.any(row => row.purchases != row.price or row.bought != "")
  table(
    columns: if bought { (auto, 1fr, auto, auto, auto, auto) } else { (1fr, auto, auto) },
    align: if bought { (left, left, right, right, right, right) } else { (left, right, right) },
    fill: striped,
    if bought { head("Name", "Package and options", "Entries", "Dances", "Registration", "Total") } else { head("Name", "Entries", "Dances") },
    ..people.rows.map(row => if bought {
      // couples share a package, and a studio can have its own price for one
      let list = if row.bought != "" and row.price != row.purchases { text(fill: muted)[ (listed at #row.price)] }
      (row.name, row.bought + list, row.entries, row.dances, row.purchases, row.total)
    } else { (row.name, row.entries, row.dances) }).flatten(),
    ..if bought { foot("Total", "", people.total.entries, people.total.dances, people.total.purchases, people.total.total) }
      else { foot("Total", people.total.entries, people.total.dances) },
  )
}

// One couple's entries, kept together where they fit on a page.
#let couple(couple) = if couple.rows.len() > 0 { block(breakable: couple.rows.len() > 38, above: 1.6em, width: 100%, table(
  columns: (5em, 1fr, 1fr, 1fr, 4em, 6em),
  align: (left, left, left, left, right, right),
  fill: (_, y) => if y > 1 and calc.odd(y) { shade },
  table.header(
    table.cell(colspan: 6, inset: (x: 5pt, y: 4pt), heading(level: 2, couple.names)),
    ..head("Type", "Dance", "Level", "Age", "Entries", "Price").children),
  ..couple.rows.map(row => (row.category, row.dance, row.level, row.age, row.count, row.amount)).flatten(),
  ..foot("Subtotal", "", "", "", couple.count, couple.total),
)) }

#let titled(name, amount) = block(width: 100%, below: 1.2em, grid(
  columns: (1fr, auto), align: (left + bottom, right + bottom),
  heading(level: 1, name),
  if amount != none { text(1.8em, weight: "bold", amount) },
))

// One student's page, or a couple's.
#let student(student) = {
  masthead
  titled("Invoice for " + student.names.join(" and "), if student.payments != none { student.payments.due } else { student.total })

  if data.payment_due != none {
    block(fill: shade, inset: 8pt, radius: 3pt, width: 100%, below: 1.2em)[*Registration and payment due:* #data.payment_due]
  }

  if data.description != none {
    block(below: 1.2em, data.description.split("\n").map(line => line.trim("\r", at: end)).join(linebreak()))
  }

  let payments = student.payments
  table(
    columns: (1fr, 5em, 7em, 8em), align: (left, right, right, right),
    head("Charges", "Entries", "Each", "Amount"),
    ..student.charges.filter(line => line.count != "0").map(line => (line.name, line.count, line.each, line.amount)).flatten(),
    ..foot("Total", "", "", student.total),
    ..if payments != none {
      if payments.everyone != none { ([*Total for everyone*], "", "", strong(payments.everyone)) }
      payments.paid.map(paid => ("Payment " + paid.date, "", "", paid.amount)).flatten()
      foot("Balance due", "", "", payments.due)
    },
  )

  block(above: 1em, text(0.9em, fill: muted, {
    student.rates.map(rate => rate.name + " " + rate.cost).join("; ")
    "."
  }))

  for entries in student.entries { couple(entries) }
}

#let overview() = {
  masthead
  titled("Invoice summary", summary.total.total)
  table(
    columns: (1fr, auto, auto, auto, auto, auto), align: (left, right, right, right, right, right), fill: striped,
    head("Studio", "People", "Entries", "Dances", "Registration", "Total"),
    ..summary.rows.map(row => (row.name, row.people, row.entries, row.dances, row.purchases, row.total)).flatten(),
    ..foot("Total", summary.total.people, summary.total.entries, summary.total.dances, summary.total.purchases, summary.total.total),
  )
}

#let main(invoice) = {
  masthead
  titled("Invoice for " + invoice.title, invoice.people.total.total)
  people(invoice.people)
  for entries in invoice.entries { couple(entries) }
}

// Each is handed out on its own, so has its own page numbers.
#let parts = ()
#if summary != none { parts.push(("Summary", overview())) }
#for invoice in data.invoices {
  // a lone student's own page says it all
  if invoice.students.len() != 1 or invoice.people.rows.len() != 1 { parts.push((invoice.title, main(invoice))) }
  for one in invoice.students { parts.push((one.names.join(" and "), student(one))) }
}
#for (index, (name, body)) in parts.enumerate() { part(index, name, body) }
