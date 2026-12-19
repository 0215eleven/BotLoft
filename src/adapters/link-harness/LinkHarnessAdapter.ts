import { createId } from '@shared/id'
import type { LinkHarnessMainEvent } from '@shared/linkHarness'
import { getBotHubBridge } from '../meta-muse/electronBridge'
import { statusAfterSendFailure } from '../sendFailure'
import {
  AdapterError,
  type AdapterEvent,
  type AdapterListener,
  type ApprovalDecision,
  type ConnectionStatus,
  type IncomingMessage,
  type MuseApproval,
  type OutgoingMessage,
  type PlatformAccount,
  type PlatformAdapter,
  type SendReceipt,
  type Unsubscribe
} from '../types'

interface RouteBinding {
  conversationId: string
  sessionId?: string
}

/**
 * Link Harness `/api/v2` + WebSocket adapter.
 *
 * Keeps Link Harness decoupled as an independent backend/plugin (`connector` + `server`),
 * while presenting local PC coding agents (Codex, Claude Code, Antigravity ACP, etc.)
 * as first-class BotLoft bots with session takeover, live streaming, tool cards, and approvals.
 */
export class LinkHarnessAdapter implements PlatformAdapter {
  readonly id = 'link-harness' as const
  readonly name = 'Link Harness'

  private readonly accounts = new Map<string, PlatformAccount>()
  private readonly statuses = new Map<string, ConnectionStatus>()
  private readonly listeners = new Set<AdapterListener>()
  /** Maps `accountId` -> active BotLoft conversation (`botId`) + Link Harness `sessionId`. */
  private readonly routes = new Map<string, RouteBinding>()
  private bridgeUnsub: Unsubscribe | null = null

  constructor() {
    this.bindBridgeEvents()
  }

  private bindBridgeEvents(): void {
    const b = getBotHubBridge()
    if (!b?.linkHarness || this.bridgeUnsub) return
    this.bridgeUnsub = b.linkHarness.onEvent((event) => this.handleMainEvent(event))
  }

  /** Associates a Link Harness account with its BotLoft bot (`conversationId`) and active session. */
  bindRoute(accountId: string, conversationId: string, sessionId?: string): void {
    this.routes.set(accountId, { conversationId, sessionId })
  }

  async listAccounts(): Promise<PlatformAccount[]> {
    this.bindBridgeEvents()
    const b = getBotHubBridge()?.linkHarness
    if (!b) return [...this.accounts.values()]
    const ids = await b.listAccounts().catch(() => [])
    const result: PlatformAccount[] = []
    for (const id of ids) {
      const st = await b.authStatus(id, false).catch(() => ({ signedIn: false as const }))
      if (!st.signedIn || !st.config) continue
      const cfg = st.config
      const label = [cfg.connectorName, cfg.runtimeName || cfg.runtimeType]
        .filter(Boolean)
        .join(' · ')
      const account: PlatformAccount = {
        id,
        platformId: 'link-harness',
        displayName: label || cfg.displayName || 'Link Harness',
        handle: cfg.email || cfg.serverUrl
      }
      this.accounts.set(id, account)
      result.push(account)
    }
    return result
  }

  async connect(accountId: string): Promise<ConnectionStatus> {
    this.bindBridgeEvents()
    const b = getBotHubBridge()?.linkHarness
    if (!b) {
      this.setStatus(accountId, 'offline', '仅支持桌面端运行')
      return 'offline'
    }
    const st = await b.authStatus(accountId, true).catch((err) => ({
      signedIn: false as const,
      error: err instanceof Error ? err.message : String(err)
    }))
    if (!st.signedIn) {
      this.setStatus(accountId, 'offline', st.error)
      return 'offline'
    }
    this.setStatus(accountId, 'online')
    return 'online'
  }

  async disconnect(accountId: string): Promise<void> {
    const b = getBotHubBridge()?.linkHarness
    await b?.unwatchSession(accountId).catch(() => undefined)
    this.setStatus(accountId, 'offline')
  }

  async sendMessage(message: OutgoingMessage): Promise<SendReceipt> {
    this.bindBridgeEvents()
    const b = getBotHubBridge()?.linkHarness
    if (!b) {
      throw new AdapterError('network', 'Link Harness 仅在桌面端主进程可用')
    }

    const clientMessageId = message.userMessageId || createId('lhmsg')
    let sessionId = message.sessionId || this.routes.get(message.accountId)?.sessionId

    try {
      if (!sessionId) {
        const created = await b.createSession(message.accountId, {
          text: message.text,
          clientMessageId
        })
        sessionId = created.id
        this.routes.set(message.accountId, {
          conversationId: message.conversationId,
          sessionId
        })
        await b.watchSession(message.accountId, sessionId).catch(() => undefined)
      } else {
        this.routes.set(message.accountId, {
          conversationId: message.conversationId,
          sessionId
        })
        await b.watchSession(message.accountId, sessionId).catch(() => undefined)
        await b.sendMessage(message.accountId, {
          sessionId,
          text: message.text,
          clientMessageId,
          autoTakeover: true
        })
      }

      message.onAccepted?.()
      this.emit({
        type: 'typing',
        sessionId,
        conversationId: message.conversationId,
        accountId: message.accountId,
        isTyping: true
      })

      return {
        messageId: clientMessageId,
        acceptedAt: Date.now(),
        sessionId
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      this.setStatus(message.accountId, statusAfterSendFailure(err), msg)
      throw new AdapterError(/401|403|失效|未登录/i.test(msg) ? 'not-connected' : 'network', msg)
    }
  }

  async listApprovals(accountId: string): Promise<MuseApproval[]> {
    const b = getBotHubBridge()?.linkHarness
    if (!b) return []
    const sessionId = this.routes.get(accountId)?.sessionId
    return b.listApprovals(accountId, sessionId).catch(() => [])
  }

  async decideApproval(
    accountId: string,
    approvalId: string,
    decision: ApprovalDecision
  ): Promise<void> {
    const b = getBotHubBridge()?.linkHarness
    if (!b) throw new AdapterError('network', 'Link Harness 不可用')
    const decoded = decodeApprovalId(approvalId)
    const sessionId = decoded?.sessionId ?? this.routes.get(accountId)?.sessionId
    const noticeId = decoded?.noticeId ?? approvalId
    if (!sessionId) {
      throw new AdapterError('not-connected', '未找到该审批对应的 Link Harness 会话')
    }
    await b.respondNotice(accountId, sessionId, noticeId, decision)
  }

  subscribe(listener: AdapterListener): Unsubscribe {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  onMessage(listener: (message: IncomingMessage) => void): Unsubscribe {
    return this.subscribe((event) => {
      if (event.type === 'message') listener(event.message)
    })
  }

  getStatus(accountId: string): ConnectionStatus {
    return this.statuses.get(accountId) ?? 'offline'
  }

  private setStatus(accountId: string, status: ConnectionStatus, detail?: string): void {
    this.statuses.set(accountId, status)
    this.emit({ type: 'status', accountId, status, detail })
  }

  private emit(event: AdapterEvent): void {
    for (const listener of this.listeners) {
      try {
        listener(event)
      } catch {
        /* isolate listener failures */
      }
    }
  }

  private handleMainEvent(event: LinkHarnessMainEvent): void {
    const route = this.routes.get(event.accountId)

    switch (event.type) {
      case 'delta': {
        if (!route) return
        if (route.sessionId && route.sessionId !== event.sessionId) return
        this.emit({
          type: 'message_delta',
          sessionId: event.sessionId,
          messageId: event.messageId,
          conversationId: route.conversationId,
          accountId: event.accountId,
          text: event.text,
          tools: event.tools
        })
        return
      }
      case 'done': {
        if (!route) return
        if (route.sessionId && route.sessionId !== event.sessionId) return
        this.emit({
          type: 'message',
          message: {
            id: event.messageId,
            sessionId: event.sessionId,
            conversationId: route.conversationId,
            accountId: event.accountId,
            text: event.text,
            createdAt: event.createdAt ?? Date.now(),
            tools: event.tools
          }
        })
        return
      }
      case 'typing': {
        if (!route) return
        if (route.sessionId && route.sessionId !== event.sessionId) return
        this.emit({
          type: 'typing',
          sessionId: event.sessionId,
          conversationId: route.conversationId,
          accountId: event.accountId,
          isTyping: event.isTyping
        })
        return
      }
      case 'status': {
        this.setStatus(event.accountId, event.status, event.detail)
        return
      }
      case 'approvals': {
        this.emit({
          type: 'approvals',
          accountId: event.accountId,
          pending: event.pending
        })
        return
      }
      case 'error': {
        this.setStatus(event.accountId, 'error', event.message)
        return
      }
      case 'user_message':
      case 'session_updated':
        return
    }
  }
}

function decodeApprovalId(approvalId: string): { sessionId: string; noticeId: string } | null {
  if (!approvalId.startsWith('lh::')) return null
  const rest = approvalId.slice(4)
  const sep = rest.indexOf('::')
  if (sep <= 0) return null
  try {
    return {
      sessionId: decodeURIComponent(rest.slice(0, sep)),
      noticeId: decodeURIComponent(rest.slice(sep + 2))
    }
  } catch {
    return null
  }
}

export function createLinkHarnessAdapter(): LinkHarnessAdapter {
  return new LinkHarnessAdapter()
}
