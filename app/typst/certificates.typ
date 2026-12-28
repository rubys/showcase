// The template that was uploaded, once for each student, with their name on it. The data is from people/certificates.typst.ruby.
#import "common.typ": data, fitted

#set document(title: "Certificates - " + data.event, date: none)
#set page(margin: 0pt)
// Centered as browsers do it, as the form shows where names go.
#set text(font: "Libertinus Serif", weight: "bold", top-edge: "ascender", bottom-edge: "descender")

// A PDF is as large as it says. A picture is as large as fits the paper, whichever way up.
#let paper = if lower(data.paper).starts-with("a") { (595.28pt, 841.89pt) } else { (612pt, 792pt) }
#let size-of(file) = {
  let (width, height) = measure(image(file))
  if not data.picture { return (width, height) }
  let (across, down) = if width > height { paper.rev() } else { paper }
  let by = calc.min(across / width, down / height)
  (width * by, height * by)
}

// Sizes are in points, and `y` is from the bottom of the page to the bottom of the box.
#let certificate(name, width, height) = {
  page(width: width, height: height, background: image("template", width: 100%, height: 100%), place(
    bottom + left, dx: data.x * 1pt, dy: -data.y * 1pt,
    box(width: data.width * 1pt, height: data.height * 1pt, align(center + horizon,
      fitted(data.width * 1pt, data.size * 1pt, fill: rgb(..data.color), name))),
  ))
  for number in range(2, data.pages + 1) {
    page(width: width, height: height, background: image("template", page: number, width: 100%, height: 100%), none)
  }
}

#if data.names.len() == 0 { page(paper: "us-letter", align(center + horizon, text(15pt, "There's nobody to make certificates for."))) }
#if data.names.len() > 0 { context {
  let (width, height) = size-of("template")
  for name in data.names { certificate(name, width, height) }
} }
