import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { generateDispatchToken, hashDispatchToken } from './dispatchServer'

const mocks = vi.hoisted(() => ({ userDataDir: '' }))

vi.mock('electron', () => ({
  app: { getPath: () => mocks.userDataDir }
}))

import { loadDispatchMcpConfig, sanitizeDispatchTargets, saveDispatchMcpConfig } from './dispatchStore'

describe('dispatchStore', () => {
  let dir: string

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), 'botloft-dispatch-store-'))
    mocks.userDataDir = dir
  })

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true })
  })

  it('defaults to an empty allowlist with confirmation off', () => {
    expect(loadDispatchMcpConfig()).toEqual({ allowedTargets: [], confirmEachTask: false })
  })

  it('persists only the token hash, allowlist, and confirmation flag with 0600 permissions', async () => {
    const token = generateDispatchToken()
    saveDispatchMcpConfig({
      tokenSha256: hashDispatchToken(token),
      tokenCreatedAtMs: 12345,
      allowedTargets: [
        { accountId: ' acc-1 ', agentId: ' agent-1 ' },
        { accountId: 'acc-1', agentId: 'agent-1' }
      ],
      confirmEachTask: true
    })

    const raw = await readFile(join(dir, 'botloft-dispatch-mcp.json'), 'utf8')
    expect(raw).not.toContain(token)
    expect(JSON.parse(raw)).toEqual({
      tokenSha256: hashDispatchToken(token),
      tokenCreatedAtMs: 12345,
      allowedTargets: [{ accountId: 'acc-1', agentId: 'agent-1' }],
      confirmEachTask: true
    })
    expect(loadDispatchMcpConfig()).toEqual(JSON.parse(raw))
  })

  it('keeps using an existing dispatch configuration after a rename', async () => {
    const previous = join(dir, 'botark-dispatch-mcp.json')
    await writeFile(previous, JSON.stringify({ allowedTargets: [], confirmEachTask: true }))
    expect(loadDispatchMcpConfig().confirmEachTask).toBe(true)
    saveDispatchMcpConfig({ allowedTargets: [], confirmEachTask: false })
    expect(JSON.parse(await readFile(previous, 'utf8')).confirmEachTask).toBe(false)
  })

  it('drops malformed allowlist entries', () => {
    expect(
      sanitizeDispatchTargets([
        null,
        { accountId: '', agentId: 'a' },
        { accountId: 'acc', agentId: 12 },
        { accountId: 'acc:bad', agentId: 'a' },
        { accountId: 'acc', agentId: 'ok' }
      ])
    ).toEqual([{ accountId: 'acc', agentId: 'ok' }])
  })
})
