import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { LinkHarnessBridge } from '@shared/bridge'
import type { LinkHarnessMainEvent } from '@shared/linkHarness'
import type { AdapterEvent } from '../types'

let eventHandler: ((event: LinkHarnessMainEvent) => void) | null = null
let mockBridge: Partial<LinkHarnessBridge> = {}

vi.mock('../meta-muse/electronBridge', () => ({
  getBotHubBridge: () => ({
    linkHarness: mockBridge
  })
}))

const { LinkHarnessAdapter } = await import('./LinkHarnessAdapter')

describe('LinkHarnessAdapter', () => {
  beforeEach(() => {
    eventHandler = null
    mockBridge = {
      listAccounts: vi.fn(async () => ['lh_1']),
      authStatus: vi.fn(async () => ({
        signedIn: true,
        config: {
          serverUrl: 'https://link-harness.ziyuegege.com',
          email: 'dev@example.com',
          connectorId: 'conn_1',
          connectorName: 'Home PC',
          runtimeType: 'codex',
          runtimeId: 'codex-cli',
          runtimeName: 'Codex'
        }
      })),
      watchSession: vi.fn(async (_accountId: string, sessionId: string) => ({
        ok: true as const,
        sessionId
      })),
      unwatchSession: vi.fn(async () => ({ ok: true as const })),
      createSession: vi.fn(async () => ({
        id: 'sess_new',
        connectorId: 'conn_1',
        runtime: 'codex',
        title: 'New task',
        status: 'active',
        takeover: true,
        updatedSeq: 1
      })),
      sendMessage: vi.fn(async (_accountId: string, params: { sessionId: string }) => ({
        ok: true as const,
        sessionId: params.sessionId,
        takeoverEnabled: true
      })),
      listApprovals: vi.fn(async () => []),
      respondNotice: vi.fn(async () => ({ ok: true as const })),
      onEvent: vi.fn((cb) => {
        eventHandler = cb
        return () => {
          eventHandler = null
        }
      })
    }
  })

  it('creates a new PC session when sending without an active sessionId', async () => {
    const adapter = new LinkHarnessAdapter()
    const accepted = vi.fn()
    const events: AdapterEvent[] = []
    adapter.subscribe((e) => events.push(e))

    const receipt = await adapter.sendMessage({
      accountId: 'lh_1',
      conversationId: 'bot_1',
      text: 'Refactor login flow',
      onAccepted: accepted
    })

    expect(mockBridge.createSession).toHaveBeenCalledWith('lh_1', {
      text: 'Refactor login flow',
      clientMessageId: expect.any(String)
    })
    expect(mockBridge.watchSession).toHaveBeenCalledWith('lh_1', 'sess_new')
    expect(accepted).toHaveBeenCalledOnce()
    expect(receipt.sessionId).toBe('sess_new')
    expect(events).toContainEqual(
      expect.objectContaining({
        type: 'typing',
        conversationId: 'bot_1',
        sessionId: 'sess_new',
        isTyping: true
      })
    )
  })

  it('sends to an existing session with autoTakeover enabled and streams deltas/done', async () => {
    const adapter = new LinkHarnessAdapter()
    adapter.bindRoute('lh_1', 'bot_1', 'sess_existing')
    const events: AdapterEvent[] = []
    adapter.subscribe((e) => events.push(e))

    const receipt = await adapter.sendMessage({
      accountId: 'lh_1',
      conversationId: 'bot_1',
      sessionId: 'sess_existing',
      text: 'Run tests'
    })

    expect(mockBridge.sendMessage).toHaveBeenCalledWith('lh_1', {
      sessionId: 'sess_existing',
      text: 'Run tests',
      clientMessageId: expect.any(String),
      autoTakeover: true
    })
    expect(receipt.sessionId).toBe('sess_existing')

    eventHandler?.({
      type: 'delta',
      accountId: 'lh_1',
      sessionId: 'sess_existing',
      messageId: 'm_1',
      text: 'Running vitest...'
    })
    eventHandler?.({
      type: 'done',
      accountId: 'lh_1',
      sessionId: 'sess_existing',
      messageId: 'm_1',
      text: 'All 10 tests passed.',
      createdAt: 1700000000000
    })

    expect(events).toContainEqual(
      expect.objectContaining({
        type: 'message_delta',
        conversationId: 'bot_1',
        sessionId: 'sess_existing',
        messageId: 'm_1',
        text: 'Running vitest...'
      })
    )
    expect(events).toContainEqual(
      expect.objectContaining({
        type: 'message',
        message: expect.objectContaining({
          id: 'm_1',
          conversationId: 'bot_1',
          sessionId: 'sess_existing',
          text: 'All 10 tests passed.'
        })
      })
    )
  })

  it('decodes compound approval IDs and forwards decisions to respondNotice', async () => {
    const adapter = new LinkHarnessAdapter()
    adapter.bindRoute('lh_1', 'bot_1', 'sess_1')

    await adapter.decideApproval('lh_1', 'lh::sess_1::notice_9', 'allow_once')

    expect(mockBridge.respondNotice).toHaveBeenCalledWith(
      'lh_1',
      'sess_1',
      'notice_9',
      'allow_once'
    )
  })
})
