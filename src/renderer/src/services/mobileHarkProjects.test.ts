import { describe, expect, it, vi } from 'vitest'
import type { MobileWorkspaceSnapshot } from '@shared/mobileSync'
import { createMobileHarkProjects } from './mobileHarkProjects'

const snapshot = (): MobileWorkspaceSnapshot => ({
  version: 1,
  updatedAtMs: 1,
  hostName: 'mac',
  selectedBotId: null,
  groups: [],
  bots: [
    { id: 'hark_bot', platformId: 'hark', name: 'Hark', groupId: 'g', activeAccountId: 'acc_h', activeSessionId: 'c1', lastActivityAt: 1 },
    { id: 'muse_bot', platformId: 'meta-muse', name: 'Muse', groupId: 'g', activeAccountId: 'acc_m', lastActivityAt: 1 }
  ],
  accounts: {},
  messages: {},
  approvals: {}
})

describe('createMobileHarkProjects', () => {
  it('fetches the list, decorates Hark bots only, and keeps identity when unchanged', async () => {
    const rpc = vi.fn(async () => ({
      ok: true as const,
      data: { conversations: [{ id: 'c1', title: null }, { id: 'c2', title: '官网', archivedAt: null }, { id: 'c3', title: '旧', archivedAt: 5 }] }
    }))
    const onChange = vi.fn()
    let t = 1_000_000
    const projects = createMobileHarkProjects({ rpc, onChange, now: () => t })

    const base = snapshot()
    expect(projects.decorate(base)).toBe(base)

    await projects.refresh('acc_h')
    expect(rpc).toHaveBeenCalledWith({ accountId: 'acc_h', op: 'listConversations' })
    expect(onChange).toHaveBeenCalledTimes(1)

    const decorated = projects.decorate(base)
    expect(decorated.bots[0]?.harkProjects).toEqual([
      { id: 'c1', title: '主会话', main: true },
      { id: 'c2', title: '官网' },
      { id: 'c3', title: '旧', archived: true }
    ])
    expect(decorated.bots[1]).toBe(base.bots[1])
    expect(projects.decorate(base).bots).toBe(decorated.bots)

    // Within the refresh gap a non-forced refresh is skipped; an identical forced result publishes nothing.
    await projects.refresh('acc_h')
    expect(rpc).toHaveBeenCalledTimes(1)
    t += 1
    await projects.refresh('acc_h', true)
    expect(rpc).toHaveBeenCalledTimes(2)
    expect(onChange).toHaveBeenCalledTimes(1)
  })

  it('shows a just-created project before Hark lists it', async () => {
    const rpc = vi.fn(async () => ({ ok: true as const, data: [{ id: 'c1', title: null }] }))
    const projects = createMobileHarkProjects({ rpc, onChange: () => undefined, now: () => 5_000 })
    await projects.refresh('acc_h')
    projects.addPending('acc_h', { id: 'c9', title: '新项目', createdAt: 5_000 })
    expect(projects.decorate(snapshot()).bots[0]?.harkProjects?.map((p) => p.id)).toContain('c9')
  })

  it('keeps the last list when the request fails', async () => {
    const rpc = vi.fn()
      .mockResolvedValueOnce({ ok: true as const, data: [{ id: 'c1', title: null }] })
      .mockResolvedValueOnce({ ok: false as const, status: 500, message: 'down' })
    let t = 0
    const projects = createMobileHarkProjects({ rpc, onChange: () => undefined, now: () => (t += 10_000) })
    await projects.refresh('acc_h')
    await projects.refresh('acc_h')
    expect(projects.projects['acc_h']).toEqual([{ id: 'c1', title: '主会话', main: true }])
  })
})
