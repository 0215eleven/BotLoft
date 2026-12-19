import { describe, expect, it } from 'vitest'
import { splitAddAgentPlatforms } from './addAgentVisibility'

describe('add-agent platform visibility', () => {
  it('keeps Gemini and other existing platforms visible, with cloud Antigravity under More', () => {
    const gemini = { id: 'gemini', usable: true }
    const hark = { id: 'hark', usable: true }
    const agy = { id: 'antigravity', usable: true }
    expect(splitAddAgentPlatforms([agy, gemini, hark])).toEqual({
      primary: [gemini, hark], more: [agy]
    })
  })

  it('does not invent an entry when the caller has no cloud Antigravity adapter', () => {
    expect(splitAddAgentPlatforms([{ id: 'gemini' }])).toEqual({
      primary: [{ id: 'gemini' }], more: []
    })
  })
})
