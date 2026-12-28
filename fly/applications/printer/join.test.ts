// bun test, with Typst installed

import { expect, test } from 'bun:test'
import { mkdtempSync, rmSync, writeFileSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { PDFArray, PDFDict, PDFDocument, PDFHexString, PDFName, PDFString } from 'pdf-lib'
import { joinPdfs } from './join'

const TYPST = process.env.TYPST || 'typst'

function make(source: string): Uint8Array {
  const dir = mkdtempSync(join(tmpdir(), 'join_'))
  try {
    writeFileSync(join(dir, 'main.typ'), source)
    const { exitCode, stderr } = Bun.spawnSync([TYPST, 'compile', join(dir, 'main.typ'), '-'], { stdout: Bun.file(join(dir, 'out.pdf')) })
    if (exitCode !== 0) throw new Error(stderr.toString())
    return new Uint8Array(require('fs').readFileSync(join(dir, 'out.pdf')))
  } finally {
    rmSync(dir, { recursive: true })
  }
}

// each bookmark's title, the page it goes to, and those under it
function bookmarks(pdf: PDFDocument, parent = pdf.catalog.lookup(PDFName.of('Outlines'), PDFDict)): any[] {
  const list: any[] = []
  const pages = pdf.getPages().map(page => page.ref)
  for (let item = parent.lookupMaybe(PDFName.of('First'), PDFDict); item; item = item.lookupMaybe(PDFName.of('Next'), PDFDict)) {
    const title = item.lookup(PDFName.of('Title')) as PDFString | PDFHexString
    list.push([title.decodeText(), pages.indexOf(item.lookup(PDFName.of('Dest'), PDFArray).get(0) as any) + 1, bookmarks(pdf, item)])
  }
  return list
}

test('pages and bookmarks of all parts, and the title', async () => {
  const joined = await PDFDocument.load(await joinPdfs([
    make('#set document(title: "Sheets")\n= Ann\n== Couples\n#pagebreak()\nmore\n#pagebreak()\n= José'),
    make('= Łukasz\n#pagebreak()\n= Zoe\n== Couples')
  ]), { updateMetadata: false })

  expect(joined.getPageCount()).toBe(5)
  expect(joined.getTitle()).toBe('Sheets')
  expect(bookmarks(joined)).toEqual([['Ann', 1, [['Couples', 1, []]]], ['José', 3, []], ['Łukasz', 4, []], ['Zoe', 5, [['Couples', 5, []]]]])
})

test('without bookmarks', async () => {
  const joined = await PDFDocument.load(await joinPdfs([make('one'), make('two')]))
  expect(joined.getPageCount()).toBe(2)
  expect(joined.catalog.get(PDFName.of('Outlines'))).toBeUndefined()
})
