import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { MuseAdapter } from '@adapters/meta-muse/adapter'
import { adapterRegistry } from '@adapters/registry'
import type { MobileSendCommand, MobileSendResult } from '@shared/mobileSync'
import { startMobileSyncBridge } from '@/services/mobileSyncBridge'
import type { Bot, BotAccount } from '@/types'
import { useBotStore } from './botStore'

const bot: Bot = {
  id: 'bot', name: 'Fixture', emoji: '', description: '', platformId: 'meta-muse', groupId: 'g-work',
  accountIds: ['account'], activeAccountId: 'account', memory: [], notes: '', createdAt: 1, unread: 0
}
const account: BotAccount = {
  id: 'account', platformId: 'meta-muse', displayName: 'Fixture', handle: '', status: 'online'
}
const command = { botId: bot.id, clientMessageId: 'phone-message', text: ' Message ' }
const store = useBotStore.getState

describe('mobile delivery', () => {
  beforeEach(() => {
    useBotStore.setState({ bots: [bot], accounts: { [account.id]: account }, messages: {}, replyingTo: {} })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('queues once using the client ID and lets the adapter determine delivery', async () => {
    const adapter = new MuseAdapter()
    vi.spyOn(adapterRegistry, 'has').mockReturnValue(true)
    vi.spyOn(adapterRegistry, 'get').mockReturnValue(adapter)
    let reject!: (error: Error) => void
    const send = vi.spyOn(adapter, 'sendMessage').mockReturnValue(new Promise((_, fail) => { reject = fail }))
    store().setReplyTarget(bot.id, { messageId: 'quoted-message', entryId: 'desktop-quote', quote: 'Old quote', role: 'bot' })

    expect(store().queueMobileMessage(command)).toEqual({ ok: true, messageId: 'phone-message' })
    expect(store().queueMobileMessage(command)).toEqual({ ok: true, messageId: 'phone-message' })
    expect(store().queueMobileMessage({ ...command, text: 'Conflicting text' })).toMatchObject({ status: 409 })
    expect(send).toHaveBeenCalledTimes(1)
    expect(send.mock.calls[0]?.[0].replyToId).toBeUndefined()
    expect(store().replyingTo[bot.id]?.entryId).toBe('desktop-quote')
    expect(store().messages[bot.id]).toMatchObject([{ id: 'phone-message', text: 'Message', delivery: 'sending' }])

    reject(new Error('Platform disconnected before accepting'))
    await vi.waitFor(() => expect(store().messages[bot.id]?.[0]).toMatchObject({
      id: 'phone-message',
      delivery: 'failed',
      error: 'Platform disconnected before accepting'
    }))
  })

  it('rejects unknown bots and offline accounts without adding a message', () => {
    expect(store().queueMobileMessage({ ...command, botId: 'missing' })).toMatchObject({ status: 404 })
    useBotStore.setState({ accounts: { [account.id]: { ...account, status: 'offline' } } })
    expect(store().queueMobileMessage(command)).toMatchObject({ status: 409 })
    expect(store().messages).toEqual({})
  })

  it('queues attachment-only mobile messages and converts dataUrl into dataBase64', () => {
    const adapter = new MuseAdapter()
    vi.spyOn(adapterRegistry, 'has').mockReturnValue(true)
    vi.spyOn(adapterRegistry, 'get').mockReturnValue(adapter)
    const send = vi.spyOn(adapter, 'sendMessage').mockResolvedValue({ messageId: 'srv-1', acceptedAt: 10 })

    const res = store().queueMobileMessage({
      botId: bot.id,
      clientMessageId: 'phone-img-1',
      text: '   ',
      attachments: [
        {
          name: 'cat.png',
          mimeType: 'image/png',
          dataUrl: 'data:image/png;base64,iVBORw0KGgo=',
          size: 9
        }
      ]
    })
    expect(res).toEqual({ ok: true, messageId: 'phone-img-1' })
    expect(send).toHaveBeenCalledTimes(1)
    expect(send.mock.calls[0]?.[0].attachments).toMatchObject([
      {
        name: 'cat.png',
        mimeType: 'image/png',
        dataBase64: 'iVBORw0KGgo='
      }
    ])
  })

  it('reconciles a retried IPC send by message ID and rejects changed attachment content', async () => {
    const adapter = new MuseAdapter()
    vi.spyOn(adapterRegistry, 'list').mockReturnValue([adapter])
    vi.spyOn(adapterRegistry, 'has').mockReturnValue(true)
    vi.spyOn(adapterRegistry, 'get').mockReturnValue(adapter)
    const send = vi.spyOn(adapter, 'sendMessage').mockResolvedValue({ messageId: 'platform-id', acceptedAt: 10 })
    let queue!: (command: MobileSendCommand) => MobileSendResult
    const noop = () => undefined
    vi.stubGlobal('window', { electron: { mobileSync: {
      getState: async () => ({ running: false, devices: [] }),
      onStateChanged: () => noop,
      onCommand: () => noop,
      onSendCommand: (handler: typeof queue) => { queue = handler; return noop },
      pushSnapshot: vi.fn(),
      pushEvent: vi.fn()
    } } })
    const stop = startMobileSyncBridge()
    try {
      const payload = (data: string) => ({
        ...command,
        attachments: [{ name: 'example.txt', mimeType: 'text/plain', dataUrl: `data:text/plain;base64,${data}` }]
      })
      expect(queue(payload('YQ=='))).toEqual({ ok: true, messageId: command.clientMessageId })
      await vi.waitFor(() => expect(store().messages[bot.id]?.[0]?.delivery).toBe('sent'))
      expect(queue(payload('YQ=='))).toEqual({ ok: true, messageId: command.clientMessageId })
      expect(queue(payload('Yg=='))).toMatchObject({ status: 409 })
      expect(send).toHaveBeenCalledOnce()
    } finally {
      stop()
    }
  })
})
