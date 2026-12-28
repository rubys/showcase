import { describe, it, expect, beforeEach } from 'vitest'
import FormBuilderController from '../../app/javascript/controllers/form_builder_controller'

// Arranging tables, or the dances on a form, by dragging them.
describe('Form Builder', () => {
  const place = (id) => {
    const { gridRow, gridColumn } = document.querySelector(`[data-id="${id}"]`).style
    return [parseInt(gridRow), parseInt(gridColumn)]
  }

  const drop = (source, target) => {
    const event = new Event('drop', { bubbles: true, cancelable: true })
    event.dataTransfer = { getData: () => source }
    target.dispatchEvent(event)
  }

  beforeEach(() => {
    document.body.innerHTML = `
      <p id="notice"></p>
      <form>
        <input id="columns" value="3">
        <div id="grid">
          <div draggable="true" data-id="1" style="grid-row: 1; grid-column: 1"><div class="name">Table 1</div></div>
          <div draggable="true" data-id="2" style="grid-row: 1; grid-column: 2"><div class="name">Table 2</div></div>
        </div>
      </form>
      <button id="save"></button>`
    // jsdom doesn't have this property
    document.querySelectorAll('#grid > div').forEach(div => { div.draggable = true })
    new FormBuilderController().connect()
  })

  it('swaps two when one is dropped on what the other says', () => {
    drop('1', document.querySelector('[data-id="2"] .name'))
    expect(place(1)).toEqual([1, 2])
    expect(place(2)).toEqual([1, 1])
  })

  it('moves one that is dropped on an empty place', () => {
    const empty = [...document.querySelectorAll('#grid > div:not([data-id])')].find(div => parseInt(div.style.gridRow) === 2)
    const to = [parseInt(empty.style.gridRow), parseInt(empty.style.gridColumn)]
    drop('1', empty)
    expect(place(1)).toEqual(to)
    expect(place(2)).toEqual([1, 2])
  })
})
