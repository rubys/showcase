// What people answered to the questions about options. The data is from ListHelper.
#import "common.typ": *
#show: printed.with("Question answers")

#let question(one) = {
  block(above: 1.4em, below: 0.7em, sticky: true, strong(one.text))
  if one.counts.len() > 0 {
    block(below: 0.9em, sticky: true, one.counts.map(it => box[#it.choice: *#it.count*]).join(h(1.6em)))
  }
  if one.answers.len() == 0 { text(fill: muted, "Nobody has answered yet.") } else {
    table(columns: (1fr, 1fr, 1.4fr), fill: striped, head("Name", "Studio", "Answer"),
      ..one.answers.map(it => (it.name, it.studio, if it.answer != none { it.answer } else { text(fill: muted, "No answer") })).flatten())
  }
}

#part(0, "Question answers", {
  titled("Question answers")
  if data.options.len() == 0 [There are no questions yet.]
  for option in data.options {
    block(above: 2em, below: 0pt, sticky: true, heading(level: 2, option.name))
    for one in option.questions { question(one) }
  }
})
