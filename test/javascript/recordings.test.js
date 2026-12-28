import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import RecordingsController from '../../app/javascript/controllers/recordings_controller'

// A judge recording what they have to say about each couple.
describe('Recordings', () => {
  let controller, track

  const settle = async () => { for (let i = 0; i < 10; i++) await Promise.resolve() }
  const clips = () => [...document.querySelectorAll('.clip')]
  const click = selector => document.querySelector(selector).click()

  class Recorder {
    static isTypeSupported = type => type === 'audio/mp4'
    constructor(stream, { mimeType }) { this.mimeType = mimeType; this.state = 'inactive' }
    start() { this.state = 'recording' }
    stop() { this.state = 'inactive'; this.ondataavailable({ data: 'sound' }); this.onstop() }
  }

  const open = async (heat, saved = '') => {
    document.body.innerHTML = `<div id="page">
      <canvas class="visualizer"></canvas>
      <select id="subject-select">
        <option value="${heat}1" data-upload-path="/upload/${heat}1">First</option>
        <option value="${heat}2" data-upload-path="/upload/${heat}2">Second</option>
      </select>
      <button class="record">Record</button><button class="stop">Stop</button>
      <section class="sound-clips">${saved}</section></div>`
    controller = new RecordingsController()
    Object.defineProperty(controller, 'element', { value: document.querySelector('#page') })
    controller.connect()
    await settle()
  }

  const record = async () => { click('.record'); click('.stop'); await settle() }

  beforeEach(() => {
    vi.useFakeTimers()
    track = { stop: vi.fn(() => { stream.active = false }) }
    const stream = { active: true, getTracks: () => [track] }
    vi.stubGlobal('navigator', { mediaDevices: { getUserMedia: vi.fn(async () => { stream.active = true; return stream }) } })
    vi.stubGlobal('MediaRecorder', Recorder)
    vi.stubGlobal('fetch', vi.fn(async path => ({ ok: true, json: async () => ({ path: `/recordings/${path.split('/').pop()}` }) })))
    vi.stubGlobal('confirm', vi.fn(() => true))
    vi.stubGlobal('alert', vi.fn())
    vi.spyOn(console, 'error').mockImplementation(() => {})
    URL.createObjectURL = () => 'blob:sound'
    RecordingsController.prototype.visualize = () => {}
  })

  afterEach(() => {
    controller.disconnect()
    vi.runAllTimers()
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })

  it('saves to the couples of the heat that is shown', async () => {
    await open(1)
    await record()
    controller.disconnect()
    await open(2)
    await record()

    expect(fetch.mock.calls.map(call => call[0])).toEqual(['/upload/11', '/upload/21'])
    expect(clips().length).toBe(1)
    // The microphone is asked for once
    vi.runAllTimers()
    expect(navigator.mediaDevices.getUserMedia).toHaveBeenCalledTimes(1)
    expect(track.stop).not.toHaveBeenCalled()
  })

  it('turns the microphone off when the judge leaves', async () => {
    await open(1)
    controller.disconnect()
    vi.runAllTimers()
    expect(track.stop).toHaveBeenCalled()
  })

  it('keeps a recording that was not saved, and tries again', async () => {
    await open(1)
    fetch.mockRejectedValueOnce(new Error('no network'))
    await record()

    expect(clips().length).toBe(1)
    expect(clips()[0].textContent).toContain("hasn't been saved")
    const leaving = new Event('turbo:before-visit', { cancelable: true })
    confirm.mockReturnValueOnce(false)
    document.dispatchEvent(leaving)
    expect(leaving.defaultPrevented).toBe(true)

    click('.unsaved button')
    await settle()
    expect(clips()[0].textContent).not.toContain("hasn't been saved")
    expect(clips()[0].dataset.path).toBe('/recordings/11')
  })

  it('deletes a new recording from the server too', async () => {
    await open(1)
    await record()
    click('.clip .delete')
    await settle()

    expect(fetch).toHaveBeenLastCalledWith('/recordings/11', expect.objectContaining({ method: 'DELETE' }))
    expect(clips().length).toBe(0)
  })

  it('shows the last recording for a couple, as only that is kept', async () => {
    await open(1, '<article class="clip" data-heat="11" data-path="/recordings/11"></article><article class="clip" data-heat="12"></article>')
    await record()
    expect(clips().map(clip => clip.dataset.heat)).toEqual(['12', '11'])
  })

  it('saves what was being recorded when the judge goes on, for the couple it was started for', async () => {
    await open(1)
    click('.record')
    expect(document.querySelector('#subject-select').disabled).toBe(true)
    controller.disconnect()
    await settle()
    expect(fetch.mock.calls[0][0]).toBe('/upload/11')
  })
})
