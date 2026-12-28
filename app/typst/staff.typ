// The professionals, and the event's own staff. The data is from ListHelper.
#import "common.typ": *
#show: printed.with("Staff")

#part(0, "Staff", {
  titled("Professionals")
  if data.professionals.len() == 0 [There are no professionals yet.] else {
    table(columns: (1fr, 1fr, auto), align: (left, left, right), fill: striped, head("Name", "Studio", "Back #"),
      ..data.professionals.map(person => (person.name, person.studio, if person.back != none { str(person.back) })).flatten())
  }
  if data.staff.len() > 0 {
    block(above: 2em, below: 0.7em, sticky: true, heading(level: 2, data.title))
    table(columns: (1fr, 1fr, auto), fill: striped, head("Name", "Role", ""), ..data.staff.map(person => (person.name, person.role, none)).flatten())
  }
})
