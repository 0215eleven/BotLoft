import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { BrowserWindow } from 'electron'

const callLog: string[] = []
const record = (name: string) => vi.fn((..._args: unknown[]) => {
  callLog.push(name)
})

const mocks = {
  registerMuseIpc: record('register:meta-muse'),
  disposeAllMuseManagers: record('shutdown:meta-muse'),
  registerGrokIpc: record('register:grok'),
  stopGrokAccountWatch: record('shutdown:grok'),
  registerHarkIpc: record('register:hark'),
  cancelHarkWatch: record('shutdown:hark'),
  registerDotIpc: record('register:dot'),
  closeCelsiusWatcher: record('shutdown:dot'),
  registerAntigravityIpc: record('register:antigravity'),
  cancelAllAntigravityRuns: record('shutdown:antigravity'),
  registerCueIpc: record('register:cue'),
  stopCueAccountWatch: record('shutdown:cue'),
  registerGeminiIpc: record('register:gemini'),
  disposeGeminiIpc: record('shutdown:gemini'),
  registerGeminiWebIpc: record('register:gemini-web'),
  cancelAllGeminiWebRuns: record('shutdown:gemini-web'),
  registerLinkHarnessIpc: record('register:link-harness'),
  disposeAllLinkHarnessWatches: record('shutdown:link-harness')
}

vi.mock('./muse/museIpc', () => ({
  registerMuseIpc: mocks.registerMuseIpc,
  disposeAllMuseManagers: mocks.disposeAllMuseManagers
}))
vi.mock('./grok/grokIpc', () => ({ registerGrokIpc: mocks.registerGrokIpc }))
vi.mock('./grok/grokWatchManager', () => ({ stopGrokAccountWatch: mocks.stopGrokAccountWatch }))
vi.mock('./hark/harkIpc', () => ({ registerHarkIpc: mocks.registerHarkIpc }))
vi.mock('./hark/harkClient', () => ({ cancelHarkWatch: mocks.cancelHarkWatch }))
vi.mock('./dot/dotIpc', () => ({ registerDotIpc: mocks.registerDotIpc }))
vi.mock('./dot/dotClient', () => ({ closeCelsiusWatcher: mocks.closeCelsiusWatcher }))
vi.mock('./antigravity/antigravityIpc', () => ({ registerAntigravityIpc: mocks.registerAntigravityIpc }))
vi.mock('./antigravity/antigravityClient', () => ({ cancelAllAntigravityRuns: mocks.cancelAllAntigravityRuns }))
vi.mock('./cue/cueIpc', () => ({ registerCueIpc: mocks.registerCueIpc }))
vi.mock('./cue/cueWatchManager', () => ({ stopCueAccountWatch: mocks.stopCueAccountWatch }))
vi.mock('./gemini/geminiIpc', () => ({
  registerGeminiIpc: mocks.registerGeminiIpc,
  disposeGeminiIpc: mocks.disposeGeminiIpc
}))
vi.mock('./gemini-web/geminiWebIpc', () => ({ registerGeminiWebIpc: mocks.registerGeminiWebIpc }))
vi.mock('./gemini-web/geminiWebClient', () => ({ cancelAllGeminiWebRuns: mocks.cancelAllGeminiWebRuns }))
vi.mock('./link-harness/linkHarnessIpc', () => ({
  registerLinkHarnessIpc: mocks.registerLinkHarnessIpc,
  disposeAllLinkHarnessWatches: mocks.disposeAllLinkHarnessWatches
}))

const {
  MAIN_PLATFORM_MODULES,
  registerMainPlatforms,
  shutdownMainPlatforms
} = await import('./platformRegistry')

describe('platformRegistry', () => {
  beforeEach(() => {
    callLog.length = 0
    for (const fn of Object.values(mocks)) fn.mockClear()
  })

  it('contains all 9 unique platforms in deterministic registration order', () => {
    const ids = MAIN_PLATFORM_MODULES.map((m) => m.id)
    expect(ids).toEqual([
      'meta-muse',
      'grok',
      'hark',
      'dot',
      'antigravity',
      'cue',
      'gemini',
      'gemini-web',
      'link-harness'
    ])
    expect(new Set(ids).size).toBe(9)
  })

  it('registers all 9 platforms and forwards getMainWindow to window-aware modules', () => {
    const win = { id: 1 } as unknown as BrowserWindow
    const getMainWindow = () => win

    registerMainPlatforms({ getMainWindow })

    expect(callLog).toEqual(MAIN_PLATFORM_MODULES.map((m) => `register:${m.id}`))
    expect(mocks.registerGeminiIpc).toHaveBeenCalledWith(getMainWindow)
  })

  it('shuts down all 9 platforms in reverse order with wildcard scopes and meta-muse last', () => {
    shutdownMainPlatforms()

    expect(callLog).toEqual([...MAIN_PLATFORM_MODULES].reverse().map((m) => `shutdown:${m.id}`))
    expect(mocks.disposeAllLinkHarnessWatches).toHaveBeenCalledOnce()
    expect(mocks.stopGrokAccountWatch).toHaveBeenCalledWith('*')
    expect(mocks.cancelHarkWatch).toHaveBeenCalledWith('*')
    expect(mocks.closeCelsiusWatcher).toHaveBeenCalledWith('*')
    expect(mocks.cancelAllAntigravityRuns).toHaveBeenCalledWith('*')
    expect(mocks.stopCueAccountWatch).toHaveBeenCalledWith('*')
    expect(mocks.disposeGeminiIpc).toHaveBeenCalledOnce()
    expect(mocks.cancelAllGeminiWebRuns).toHaveBeenCalledWith('*')
    expect(mocks.disposeAllMuseManagers).toHaveBeenCalledOnce()
  })

  it('isolates errors during shutdown so every remaining platform still tears down', () => {
    const failures: Array<{ id: string; message: string }> = []
    mocks.cancelAllAntigravityRuns.mockImplementationOnce(() => {
      throw new Error('antigravity boom')
    })

    shutdownMainPlatforms(MAIN_PLATFORM_MODULES, (id, err) => {
      failures.push({ id, message: err instanceof Error ? err.message : String(err) })
    })

    expect(failures).toEqual([{ id: 'antigravity', message: 'antigravity boom' }])
    expect(mocks.disposeAllMuseManagers).toHaveBeenCalledOnce()
    expect(mocks.stopGrokAccountWatch).toHaveBeenCalledWith('*')
  })
})
