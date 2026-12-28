// Join PDFs into one, with the title of the first and the bookmarks of all.

import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFObject, PDFRef } from 'pdf-lib'

interface Bookmark {
  title: PDFObject
  // where: a page of the joined PDF, and the place on it
  to: PDFObject[] | null
  count: PDFObject | undefined
  children: Bookmark[]
}

export async function joinPdfs(pdfs: Uint8Array[]): Promise<Uint8Array> {
  const joined = await PDFDocument.create()
  const bookmarks: Bookmark[] = []

  for (const [index, bytes] of pdfs.entries()) {
    const part = await PDFDocument.load(bytes, { updateMetadata: false })
    if (index === 0) {
      if (part.getTitle()) joined.setTitle(part.getTitle()!)
      if (part.getCreator()) joined.setCreator(part.getCreator()!)
    }

    const pages = await joined.copyPages(part, part.getPageIndices())
    for (const page of pages) joined.addPage(page)

    // the pages of this part, as it calls them, and as the joined PDF does
    const renamed = new Map(part.getPages().map((page, i) => [page.ref.toString(), pages[i].ref]))
    bookmarks.push(...read(part, part.catalog.lookupMaybe(PDFName.of('Outlines'), PDFDict), renamed))
  }

  if (bookmarks.length > 0) {
    const root = joined.context.nextRef()
    const outlines = joined.context.obj({ Type: 'Outlines' })
    joined.context.assign(root, outlines)
    write(joined, root, outlines, bookmarks)
    outlines.set(PDFName.of('Count'), PDFNumber.of(bookmarks.length))
    joined.catalog.set(PDFName.of('Outlines'), root)
  }

  return await joined.save()
}

// The bookmarks under one, or under the outline itself.
function read(pdf: PDFDocument, parent: PDFDict | undefined, renamed: Map<string, PDFRef>): Bookmark[] {
  const found: Bookmark[] = []
  let item = parent?.lookupMaybe(PDFName.of('First'), PDFDict)

  while (item) {
    const dest = item.lookup(PDFName.of('Dest'))
    let to: PDFObject[] | null = null
    if (dest instanceof PDFArray) {
      const [page, ...place] = dest.asArray()
      const ref = renamed.get(page.toString())
      if (ref) to = [ref, ...place]
    }

    found.push({
      title: item.lookup(PDFName.of('Title'))!, to,
      count: item.lookup(PDFName.of('Count')),
      children: read(pdf, item, renamed)
    })
    item = item.lookupMaybe(PDFName.of('Next'), PDFDict)
  }

  return found
}

function write(pdf: PDFDocument, parent: PDFRef, dict: PDFDict, bookmarks: Bookmark[]) {
  const refs = bookmarks.map(() => pdf.context.nextRef())
  dict.set(PDFName.of('First'), refs[0])
  dict.set(PDFName.of('Last'), refs[refs.length - 1])

  for (const [i, bookmark] of bookmarks.entries()) {
    const item = pdf.context.obj({})
    item.set(PDFName.of('Title'), bookmark.title)
    item.set(PDFName.of('Parent'), parent)
    if (i > 0) item.set(PDFName.of('Prev'), refs[i - 1])
    if (i < refs.length - 1) item.set(PDFName.of('Next'), refs[i + 1])
    if (bookmark.to) item.set(PDFName.of('Dest'), pdf.context.obj(bookmark.to))
    if (bookmark.children.length > 0) {
      write(pdf, refs[i], item, bookmark.children)
      item.set(PDFName.of('Count'), bookmark.count || PDFNumber.of(-bookmark.children.length))
    }
    pdf.context.assign(refs[i], item)
  }
}
