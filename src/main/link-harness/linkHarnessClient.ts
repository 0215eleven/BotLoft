/**
 * Link Harness `/api/v2` HTTP + WebSocket realtime client (Electron main process).
 *
 * Talks to an existing Link Harness server (`https://...`) using standard V2
 * user JWT auth, session snapshots, takeover, runtime messages/interrupt,
 * notice (approval) responses, and single-use ticket session WebSockets.
 */
import { randomUUID } from 'node:crypto'
import WebSocket from 'ws'
import type { ApprovalDecision, MuseApproval } from '@shared/museApprovals'
import type {
  LinkHarnessAuthStatus,
  LinkHarnessConfig,
  LinkHarnessConnector,
  LinkHarnessLoginDraft,
  LinkHarnessMainEvent,
  LinkHarnessNotice,
  LinkHarnessProject,
  LinkHarnessRuntime,
  LinkHarnessSession,
  LinkHarnessSessionSnapshot,
  LinkHarnessTimelineItem
} from '@shared/linkHarness'
import {
  buildLinkHarnessApiUrl,
  buildLinkHarnessSessionWsUrl,
  deriveLinkHarnessPasswordVerifier,
  extractTimelineMessageText,
  filterLinkHarnessSessions,
  isLinkHarnessRuntimeBusy,
  normalizeLinkHarnessServerUrl,
  noticesToApprovals,
  parseIsoTimestamp,
  resolveLinkHarnessNoticeActionId,
  timelineItemsToChatMessages
} from './linkHarnessProtocol'
import {
  clearLinkHarnessCredentials,
  publicLinkHarnessConfig,
  readLinkHarnessCredentials,
  saveLinkHarnessCredentials,
  type LinkHarnessCredentials
} from './linkHarnessStore'

const HTTP_TIMEOUT_MS = 30_000
const WS_HEARTBEAT_TIMEOUT_MS = 45_000
const WS_WATCHDOG_INTERVAL_MS = 15_000
const WS_RECONNECT_BASE_MS = 1_500
const WS_RECONNECT_MAX_MS = 30_000

type EventEmitter = (event: LinkHarnessMainEvent) => void

export class LinkHarnessHttpError extends Error {
  readonly status: number
  readonly code?: string
  constructor(status: number, message: string, code?: string) {
    super(message)
    this.name = 'LinkHarnessHttpError'
    this.status = status
    this.code = code
  }
}

interface RawAuthResponse {
  userId: string
  email?: string | null
  displayName?: string | null
  accessToken: string
}

interface RawAuthMeResponse {
  userId: string
  email?: string | null
  displayName?: string | null
  disabled?: boolean
}

interface RawSnapshotResponse {
  session: LinkHarnessSession
  timeline?: {
    items?: LinkHarnessTimelineItem[]
    hasMore?: boolean
    nextSeq?: number
  }
  runtimeState?: {
    status?: string | null
  } | null
  notices?: LinkHarnessNotice[]
  eventCursor?: string | null
}

interface RawEventEnvelope {
  type?: string
  sessionId?: string
  sequence?: number
  cursor?: string
  payload?: Record<string, unknown>
}

interface RawEventRecoveryResponse {
  events?: RawEventEnvelope[]
  nextCursor?: string | null
  snapshotRequired?: boolean
}

interface SessionWatchState {
  accountId: string
  sessionId: string
  clientId: string
  closed: boolean
  ws: WebSocket | null
  watchdogTimer: ReturnType<typeof setInterval> | null
  reconnectTimer: ReturnType<typeof setTimeout> | null
  reconnectAttempt: number
  lastFrameAt: number
  eventCursor: string | null
  sessionMeta: LinkHarnessSession | null
  itemsById: Map<string, LinkHarnessTimelineItem>
  noticesById: Map<string, LinkHarnessNotice>
  emittedUserIds: Set<string>
  lastAssistantTextById: Map<string, string>
  onEvent: EventEmitter
}

const activeWatches = new Map<string, SessionWatchState>()
/** Recent notices cache (`accountId:sessionId:noticeId` -> notice) so approval responses know exact actionIds. */
const recentNoticesCache = new Map<string, LinkHarnessNotice>()

function noticeCacheKey(accountId: string, sessionId: string, noticeId: string): string {
  return `${accountId}::${sessionId}::${noticeId}`
}

function cacheNotices(accountId: string, sessionId: string, notices: readonly LinkHarnessNotice[]): void {
  for (const notice of notices) {
    recentNoticesCache.set(noticeCacheKey(accountId, notice.sessionId || sessionId, notice.noticeId), notice)
  }
}

function extractErrorMessage(payload: unknown, fallback: string): { message: string; code?: string } {
  if (!payload || typeof payload !== 'object') return { message: fallback }
  const rec = payload as Record<string, unknown>
  const detail = rec.detail
  if (typeof detail === 'string' && detail.trim()) {
    return { message: detail.trim(), code: typeof rec.code === 'string' ? rec.code : undefined }
  }
  if (detail && typeof detail === 'object') {
    const d = detail as Record<string, unknown>
    const msg = typeof d.message === 'string' ? d.message : typeof d.detail === 'string' ? d.detail : undefined
    const code = typeof d.code === 'string' ? d.code : undefined
    if (msg) return { message: msg, code }
  }
  if (rec.error && typeof rec.error === 'object') {
    const e = rec.error as Record<string, unknown>
    if (typeof e.message === 'string' && e.message.trim()) {
      return { message: e.message.trim(), code: typeof e.code === 'string' ? e.code : undefined }
    }
  }
  if (typeof rec.message === 'string' && rec.message.trim()) {
    return { message: rec.message.trim(), code: typeof rec.code === 'string' ? rec.code : undefined }
  }
  return { message: fallback }
}

async function apiRequest<T>(
  serverUrl: string,
  path: string,
  options: {
    method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'
    token?: string
    body?: unknown
    query?: Record<string, string | number | boolean | undefined | null>
    timeoutMs?: number
  } = {}
): Promise<T> {
  const url = new URL(buildLinkHarnessApiUrl(serverUrl, path))
  if (options.query) {
    for (const [k, v] of Object.entries(options.query)) {
      if (v === undefined || v === null) continue
      url.searchParams.set(k, String(v))
    }
  }

  const headers: Record<string, string> = {
    Accept: 'application/json'
  }
  if (options.token) {
    headers.Authorization = `Bearer ${options.token}`
  }
  let body: string | undefined
  if (options.body !== undefined) {
    headers['Content-Type'] = 'application/json'
    body = JSON.stringify(options.body)
  }

  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), options.timeoutMs ?? HTTP_TIMEOUT_MS)
  try {
    const res = await fetch(url.toString(), {
      method: options.method ?? 'GET',
      headers,
      body,
      signal: controller.signal
    })
    if (res.status === 204) return undefined as T
    const text = await res.text()
    let parsed: unknown = null
    if (text) {
      try {
        parsed = JSON.parse(text)
      } catch {
        parsed = text
      }
    }
    if (!res.ok) {
      const { message, code } = extractErrorMessage(parsed, `HTTP ${res.status}`)
      throw new LinkHarnessHttpError(res.status, message, code)
    }
    return parsed as T
  } catch (err) {
    if (err instanceof LinkHarnessHttpError) throw err
    if (err instanceof Error && err.name === 'AbortError') {
      throw new LinkHarnessHttpError(0, 'Link Harness 请求超时，请检查服务器连接')
    }
    throw new LinkHarnessHttpError(0, err instanceof Error ? err.message : '网络请求失败')
  } finally {
    clearTimeout(timeout)
  }
}

async function requireCredentials(accountId: string): Promise<LinkHarnessCredentials> {
  const creds = await readLinkHarnessCredentials(accountId)
  if (!creds) throw new Error('Link Harness 账号尚未登录')
  return creds
}

/** Authenticates against Link Harness `/api/v2` via email+password or direct Bearer token. */
export async function loginLinkHarness(
  accountId: string,
  draft: LinkHarnessLoginDraft
): Promise<LinkHarnessAuthStatus> {
  const serverUrl = normalizeLinkHarnessServerUrl(draft.serverUrl)
  const existing = await readLinkHarnessCredentials(accountId).catch(() => null)
  let accessToken = draft.accessToken?.trim()
  let userId = existing?.userId
  let email = draft.email?.trim().toLowerCase() || existing?.email
  let displayName = existing?.displayName

  if (accessToken) {
    const me = await apiRequest<RawAuthMeResponse>(serverUrl, '/auth/me', { token: accessToken })
    userId = me.userId
    email = me.email ?? email
    displayName = me.displayName ?? displayName
  } else if (email && draft.password) {
    const saltRes = await apiRequest<{ salt: string }>(serverUrl, '/auth/password-salt', {
      method: 'POST',
      body: { email }
    })
    if (!saltRes?.salt) {
      throw new Error('Link Harness 服务器未返回密码盐值')
    }
    const passwordVerifier = deriveLinkHarnessPasswordVerifier(draft.password, saltRes.salt)
    const loginRes = await apiRequest<RawAuthResponse>(serverUrl, '/auth/login', {
      method: 'POST',
      body: { email, passwordVerifier }
    })
    accessToken = loginRes.accessToken
    userId = loginRes.userId
    email = loginRes.email ?? email
    displayName = loginRes.displayName ?? displayName
  } else if (existing && existing.serverUrl === serverUrl) {
    accessToken = existing.accessToken
    const me = await apiRequest<RawAuthMeResponse>(serverUrl, '/auth/me', { token: accessToken })
    userId = me.userId
    email = me.email ?? email
    displayName = me.displayName ?? displayName
  } else {
    throw new Error('请输入 Link Harness 邮箱和密码，或直接粘贴访问令牌')
  }

  const config = await saveLinkHarnessCredentials(accountId, {
    serverUrl,
    accessToken,
    userId,
    email,
    displayName,
    connectorId: draft.connectorId ?? existing?.connectorId,
    connectorName: draft.connectorName ?? existing?.connectorName,
    runtimeType: draft.runtimeType ?? existing?.runtimeType,
    runtimeId: draft.runtimeId ?? existing?.runtimeId,
    runtimeName: draft.runtimeName ?? existing?.runtimeName,
    defaultProjectId: draft.defaultProjectId ?? existing?.defaultProjectId,
    defaultCwd: draft.defaultCwd ?? existing?.defaultCwd
  })

  return { signedIn: true, config }
}

export async function getLinkHarnessAuthStatus(
  accountId: string,
  verifyRemote = false
): Promise<LinkHarnessAuthStatus> {
  try {
    const creds = await readLinkHarnessCredentials(accountId)
    if (!creds) return { signedIn: false }
    if (verifyRemote) {
      const me = await apiRequest<RawAuthMeResponse>(creds.serverUrl, '/auth/me', {
        token: creds.accessToken,
        timeoutMs: 12_000
      })
      if (me.disabled) return { signedIn: false, error: '账号已被禁用' }
    }
    return { signedIn: true, config: publicLinkHarnessConfig(creds) }
  } catch (err) {
    if (err instanceof LinkHarnessHttpError && (err.status === 401 || err.status === 403)) {
      return { signedIn: false, error: '登录凭证已失效，请重新登录 Link Harness' }
    }
    const fallback = await readLinkHarnessCredentials(accountId).catch(() => null)
    return {
      signedIn: Boolean(fallback),
      config: fallback ? publicLinkHarnessConfig(fallback) : undefined,
      error: err instanceof Error ? err.message : String(err)
    }
  }
}

export async function clearLinkHarnessAuth(accountId: string): Promise<{ signedIn: false }> {
  if (accountId === '*') {
    disposeAllLinkHarnessWatches()
  } else {
    unwatchLinkHarnessSession(accountId)
  }
  return clearLinkHarnessCredentials(accountId)
}

export async function listLinkHarnessConnectors(accountId: string): Promise<LinkHarnessConnector[]> {
  const creds = await requireCredentials(accountId)
  const res = await apiRequest<{ connectors?: LinkHarnessConnector[] }>(creds.serverUrl, '/connectors', {
    token: creds.accessToken
  })
  return Array.isArray(res?.connectors) ? res.connectors : []
}

export async function listLinkHarnessRuntimes(
  accountId: string,
  connectorId: string
): Promise<LinkHarnessRuntime[]> {
  const creds = await requireCredentials(accountId)
  const res = await apiRequest<{ runtimes?: LinkHarnessRuntime[] }>(
    creds.serverUrl,
    `/connectors/${encodeURIComponent(connectorId)}/runtimes`,
    { token: creds.accessToken }
  )
  return Array.isArray(res?.runtimes) ? res.runtimes : []
}

export async function listLinkHarnessProjects(accountId: string): Promise<LinkHarnessProject[]> {
  const creds = await requireCredentials(accountId)
  const res = await apiRequest<{ projects?: LinkHarnessProject[] }>(creds.serverUrl, '/projects', {
    token: creds.accessToken
  })
  return Array.isArray(res?.projects) ? res.projects : []
}

export async function listLinkHarnessSessions(
  accountId: string,
  options: { all?: boolean; limit?: number } = {}
): Promise<LinkHarnessSession[]> {
  const creds = await requireCredentials(accountId)
  const res = await apiRequest<{ sessions?: LinkHarnessSession[] }>(creds.serverUrl, '/sessions', {
    token: creds.accessToken,
    query: { archived: false, limit: options.limit ?? 100 }
  })
  const sessions = Array.isArray(res?.sessions) ? res.sessions : []
  if (options.all) return sessions
  return filterLinkHarnessSessions(sessions, {
    connectorId: creds.connectorId,
    runtimeType: creds.runtimeType,
    runtimeId: creds.runtimeId
  })
}

export async function getLinkHarnessSessionSnapshot(
  accountId: string,
  sessionId: string,
  limit = 200
): Promise<LinkHarnessSessionSnapshot> {
  const creds = await requireCredentials(accountId)
  const raw = await apiRequest<RawSnapshotResponse>(
    creds.serverUrl,
    `/sessions/${encodeURIComponent(sessionId)}/snapshot`,
    { token: creds.accessToken, query: { limit } }
  )
  const items = Array.isArray(raw?.timeline?.items) ? raw.timeline.items : []
  const notices = Array.isArray(raw?.notices) ? raw.notices : []
  cacheNotices(accountId, sessionId, notices)
  const runtimeLabel = creds.runtimeName || raw.session?.runtimeName || raw.session?.runtime
  return {
    session: raw.session,
    messages: timelineItemsToChatMessages(items),
    approvals: noticesToApprovals(notices, sessionId, runtimeLabel),
    notices,
    eventCursor: raw.eventCursor ?? undefined,
    runtimeStatus: raw.runtimeState?.status ?? raw.session?.status
  }
}

export async function setLinkHarnessTakeover(
  accountId: string,
  sessionId: string,
  enabled: boolean,
  onEvent?: EventEmitter
): Promise<LinkHarnessSession> {
  const creds = await requireCredentials(accountId)
  const res = await apiRequest<{ session: LinkHarnessSession }>(
    creds.serverUrl,
    `/sessions/${encodeURIComponent(sessionId)}/takeover`,
    {
      method: enabled ? 'POST' : 'DELETE',
      token: creds.accessToken
    }
  )
  const watch = activeWatches.get(accountId)
  if (watch && watch.sessionId === sessionId && res.session) {
    watch.sessionMeta = res.session
  }
  if (res.session) {
    const emitter = onEvent ?? watch?.onEvent
    emitter?.({ type: 'session_updated', accountId, session: res.session })
  }
  return res.session
}

async function resolveProjectForNewSession(
  creds: LinkHarnessCredentials,
  connectorId: string,
  preferredProjectId?: string,
  preferredCwd?: string
): Promise<{ projectId: string; cwd?: string }> {
  const projects = await apiRequest<{ projects?: LinkHarnessProject[] }>(creds.serverUrl, '/projects', {
    token: creds.accessToken
  }).then((r) => (Array.isArray(r?.projects) ? r.projects : []))

  const connectorProjects = projects.filter((p) => p.connectorId === connectorId)
  if (preferredProjectId) {
    const found = connectorProjects.find((p) => p.id === preferredProjectId)
    if (found) return { projectId: found.id, cwd: preferredCwd || found.cwd || undefined }
  }
  if (preferredCwd) {
    const norm = preferredCwd.trim().toLowerCase()
    const match = connectorProjects.find((p) => (p.cwd ?? '').trim().toLowerCase() === norm)
    if (match) return { projectId: match.id, cwd: match.cwd ?? preferredCwd }
    const created = await apiRequest<{ project: LinkHarnessProject }>(creds.serverUrl, '/projects', {
      method: 'POST',
      token: creds.accessToken,
      body: {
        connectorId,
        cwd: preferredCwd.trim(),
        name: preferredCwd.trim().split(/[\\/]/).filter(Boolean).pop() || 'Workspace'
      }
    })
    return { projectId: created.project.id, cwd: created.project.cwd ?? preferredCwd.trim() }
  }
  if (creds.defaultProjectId) {
    const found = connectorProjects.find((p) => p.id === creds.defaultProjectId)
    if (found) return { projectId: found.id, cwd: found.cwd ?? creds.defaultCwd }
  }
  if (connectorProjects.length > 0) {
    const first = connectorProjects[0]!
    return { projectId: first.id, cwd: first.cwd ?? undefined }
  }
  throw new Error('该电脑在 Link Harness 中还没有可用项目目录，请先在 Link Harness 或配置中指定默认项目目录')
}

export async function createAndStartLinkHarnessSession(
  accountId: string,
  params: {
    text: string
    connectorId?: string
    projectId?: string
    cwd?: string
    runtimeType?: string
    runtimeId?: string
    title?: string
    clientMessageId?: string
  }
): Promise<LinkHarnessSession> {
  const creds = await requireCredentials(accountId)
  const connectorId = params.connectorId || creds.connectorId
  if (!connectorId) {
    throw new Error('未选择目标电脑（Connector），请先在 Link Harness 账号设置中选择电脑')
  }
  const runtime = params.runtimeType || creds.runtimeType || 'codex'
  const runtimeId = params.runtimeId || creds.runtimeId
  const { projectId, cwd } = await resolveProjectForNewSession(
    creds,
    connectorId,
    params.projectId,
    params.cwd || creds.defaultCwd
  )

  const res = await apiRequest<{ session: LinkHarnessSession }>(
    creds.serverUrl,
    '/sessions/create-and-start',
    {
      method: 'POST',
      token: creds.accessToken,
      body: {
        connectorId,
        projectId,
        runtime,
        ...(runtimeId ? { runtimeId } : {}),
        ...(params.title ? { title: params.title } : {}),
        ...(cwd ? { cwd } : {}),
        content: params.text,
        selections: {},
        runtimeOptions: {},
        attachments: [],
        ...(params.clientMessageId ? { clientMessageId: params.clientMessageId } : {})
      }
    }
  )
  return res.session
}

export async function sendLinkHarnessMessage(
  accountId: string,
  params: {
    sessionId: string
    text: string
    clientMessageId?: string
    autoTakeover?: boolean
  },
  onEvent?: EventEmitter
): Promise<{ ok: true; sessionId: string; takeoverEnabled: boolean }> {
  const creds = await requireCredentials(accountId)
  let takeoverEnabled = false

  if (params.autoTakeover !== false) {
    const watch = activeWatches.get(accountId)
    const knownTakeover = watch?.sessionId === params.sessionId ? watch.sessionMeta?.takeover : undefined
    if (knownTakeover !== true) {
      try {
        const meta = await setLinkHarnessTakeover(accountId, params.sessionId, true, onEvent)
        takeoverEnabled = Boolean(meta?.takeover)
      } catch {
        // Some runtimes / sessions are already owned or don't require explicit takeover; proceed to send.
      }
    } else {
      takeoverEnabled = true
    }
  }

  const sendBody = {
    content: params.text,
    attachments: [],
    ...(params.clientMessageId ? { clientMessageId: params.clientMessageId } : {}),
    queue: 'auto'
  }

  try {
    await apiRequest<{ ok?: boolean; error?: { message?: string } }>(
      creds.serverUrl,
      `/sessions/${encodeURIComponent(params.sessionId)}/runtime/messages`,
      {
        method: 'POST',
        token: creds.accessToken,
        body: sendBody
      }
    )
  } catch (err) {
    // Older servers that reject unknown `queue` field with 422: retry once without `queue`.
    if (err instanceof LinkHarnessHttpError && err.status === 422) {
      await apiRequest<{ ok?: boolean }>(
        creds.serverUrl,
        `/sessions/${encodeURIComponent(params.sessionId)}/runtime/messages`,
        {
          method: 'POST',
          token: creds.accessToken,
          body: {
            content: params.text,
            attachments: [],
            ...(params.clientMessageId ? { clientMessageId: params.clientMessageId } : {})
          }
        }
      )
    } else {
      throw err
    }
  }

  return { ok: true, sessionId: params.sessionId, takeoverEnabled }
}

export async function interruptLinkHarnessSession(
  accountId: string,
  sessionId: string
): Promise<{ ok: true }> {
  const creds = await requireCredentials(accountId)
  await apiRequest(creds.serverUrl, `/sessions/${encodeURIComponent(sessionId)}/runtime/interrupt`, {
    method: 'POST',
    token: creds.accessToken
  })
  return { ok: true }
}

export async function listLinkHarnessSessionApprovals(
  accountId: string,
  sessionId?: string
): Promise<MuseApproval[]> {
  const creds = await requireCredentials(accountId)
  const targetSessionId = sessionId ?? activeWatches.get(accountId)?.sessionId
  if (!targetSessionId) return []
  const res = await apiRequest<{ notices?: LinkHarnessNotice[] }>(
    creds.serverUrl,
    `/sessions/${encodeURIComponent(targetSessionId)}/runtime/notices`,
    { token: creds.accessToken }
  )
  const notices = Array.isArray(res?.notices) ? res.notices : []
  cacheNotices(accountId, targetSessionId, notices)
  return noticesToApprovals(notices, targetSessionId, creds.runtimeName || creds.runtimeType)
}

export async function respondLinkHarnessNotice(
  accountId: string,
  sessionId: string,
  noticeId: string,
  decision: ApprovalDecision
): Promise<{ ok: true }> {
  const creds = await requireCredentials(accountId)
  const cachedNotice = recentNoticesCache.get(noticeCacheKey(accountId, sessionId, noticeId))
  const actionId = resolveLinkHarnessNoticeActionId(decision, cachedNotice)
  await apiRequest(
    creds.serverUrl,
    `/sessions/${encodeURIComponent(sessionId)}/runtime/notices/${encodeURIComponent(noticeId)}/respond`,
    {
      method: 'POST',
      token: creds.accessToken,
      body: { actionId }
    }
  )
  return { ok: true }
}

// ---------------------------------------------------------------------------
// Realtime Session WebSocket Watcher
// ---------------------------------------------------------------------------

function cleanupWatchTimers(state: SessionWatchState): void {
  if (state.watchdogTimer) {
    clearInterval(state.watchdogTimer)
    state.watchdogTimer = null
  }
  if (state.reconnectTimer) {
    clearTimeout(state.reconnectTimer)
    state.reconnectTimer = null
  }
}

function closeWatchSocket(state: SessionWatchState): void {
  if (state.ws) {
    try {
      state.ws.removeAllListeners()
      state.ws.close()
    } catch {
      /* ignore close errors */
    }
    state.ws = null
  }
}

export function unwatchLinkHarnessSession(accountId: string, sessionId?: string): void {
  const existing = activeWatches.get(accountId)
  if (!existing) return
  if (sessionId && existing.sessionId !== sessionId) return
  existing.closed = true
  cleanupWatchTimers(existing)
  closeWatchSocket(existing)
  activeWatches.delete(accountId)
}

export function disposeAllLinkHarnessWatches(): void {
  for (const accountId of [...activeWatches.keys()]) {
    unwatchLinkHarnessSession(accountId)
  }
}

function emitApprovalsFromWatch(state: SessionWatchState, runtimeLabel?: string): void {
  const notices = [...state.noticesById.values()]
  cacheNotices(state.accountId, state.sessionId, notices)
  const pending = noticesToApprovals(notices, state.sessionId, runtimeLabel)
  state.onEvent({
    type: 'approvals',
    accountId: state.accountId,
    sessionId: state.sessionId,
    pending
  })
}

function emitLatestAssistantFromWatch(state: SessionWatchState, changedItem: LinkHarnessTimelineItem): void {
  const messages = timelineItemsToChatMessages([...state.itemsById.values()])

  if (changedItem.type === 'message' && (changedItem.role ?? '').toLowerCase() === 'user') {
    if (!state.emittedUserIds.has(changedItem.id)) {
      state.emittedUserIds.add(changedItem.id)
      const text = extractTimelineMessageText(changedItem)
      if (text.trim()) {
        state.onEvent({
          type: 'user_message',
          accountId: state.accountId,
          sessionId: state.sessionId,
          messageId: changedItem.id,
          text,
          createdAt: parseIsoTimestamp(changedItem.createdAt)
        })
      }
    }
    return
  }

  // Locate the bot message corresponding to this timeline item or the latest bot message.
  let target = messages.find((m) => m.id === changedItem.id && m.role === 'bot')
  if (!target) {
    for (let i = messages.length - 1; i >= 0; i--) {
      if (messages[i]!.role === 'bot') {
        target = messages[i]!
        break
      }
    }
  }
  if (!target) return

  const isTerminal =
    changedItem.type === 'turn.end' ||
    (changedItem.type === 'message' &&
      ['done', 'failed', 'cancelled', 'interrupted'].includes((changedItem.status ?? '').toLowerCase()))

  state.lastAssistantTextById.set(target.id, target.text)

  if (isTerminal) {
    state.onEvent({
      type: 'done',
      accountId: state.accountId,
      sessionId: state.sessionId,
      messageId: target.id,
      text: target.text,
      tools: target.tools,
      createdAt: target.createdAt
    })
  } else {
    state.onEvent({
      type: 'delta',
      accountId: state.accountId,
      sessionId: state.sessionId,
      messageId: target.id,
      text: target.text,
      tools: target.tools
    })
  }
}

function applyWatchEnvelope(
  state: SessionWatchState,
  envelope: RawEventEnvelope,
  runtimeLabel?: string,
  onRefetch?: () => void
): void {
  if (typeof envelope.cursor === 'string' && envelope.cursor) {
    state.eventCursor = envelope.cursor
  }
  const type = envelope.type ?? ''
  const payload = envelope.payload ?? {}

  switch (type) {
    case 'session.subscribed':
    case 'keepalive':
      return

    case 'session.meta.updated': {
      const session = (payload.session ?? payload) as LinkHarnessSession | undefined
      if (session && typeof session.id === 'string') {
        state.sessionMeta = session
        state.onEvent({
          type: 'session_updated',
          accountId: state.accountId,
          session
        })
      }
      return
    }

    case 'timeline.snapshot': {
      const items = Array.isArray(payload.items) ? (payload.items as LinkHarnessTimelineItem[]) : []
      state.itemsById.clear()
      for (const item of items) {
        if (item?.id) state.itemsById.set(item.id, item)
      }
      const last = items[items.length - 1]
      if (last) emitLatestAssistantFromWatch(state, last)
      return
    }

    case 'timeline.item_created':
    case 'timeline.item_updated': {
      const item = (payload.item ?? payload) as LinkHarnessTimelineItem | undefined
      if (!item || typeof item.id !== 'string') return
      state.itemsById.set(item.id, item)
      emitLatestAssistantFromWatch(state, item)
      return
    }

    case 'runtime.state.updated': {
      const rawState = (payload.state ?? payload) as Record<string, unknown>
      const statusStr = typeof rawState.status === 'string' ? rawState.status : undefined
      const busy = isLinkHarnessRuntimeBusy(statusStr)
      state.onEvent({
        type: 'typing',
        accountId: state.accountId,
        sessionId: state.sessionId,
        isTyping: busy
      })
      state.onEvent({
        type: 'status',
        accountId: state.accountId,
        status:
          statusStr === 'waiting_approval'
            ? 'attention'
            : busy
              ? 'busy'
              : statusStr === 'error'
                ? 'error'
                : 'online',
        detail: statusStr
      })
      return
    }

    case 'runtime.notice.snapshot': {
      const notices = Array.isArray(payload.notices) ? (payload.notices as LinkHarnessNotice[]) : []
      state.noticesById.clear()
      for (const n of notices) {
        if (n?.noticeId) state.noticesById.set(n.noticeId, n)
      }
      emitApprovalsFromWatch(state, runtimeLabel)
      return
    }

    case 'runtime.notice.updated': {
      const notice = (payload.notice ?? payload) as LinkHarnessNotice | undefined
      if (!notice || typeof notice.noticeId !== 'string') return
      state.noticesById.set(notice.noticeId, notice)
      emitApprovalsFromWatch(state, runtimeLabel)
      return
    }

    case 'session.refetch_required':
    case 'runtime.refetch_required': {
      onRefetch?.()
      return
    }
  }
}

async function seedWatchFromSnapshot(
  state: SessionWatchState,
  creds: LinkHarnessCredentials
): Promise<void> {
  const raw = await apiRequest<RawSnapshotResponse>(
    creds.serverUrl,
    `/sessions/${encodeURIComponent(state.sessionId)}/snapshot`,
    { token: creds.accessToken, query: { limit: 200 } }
  )
  if (state.closed) return
  state.sessionMeta = raw.session ?? state.sessionMeta
  if (raw.eventCursor) state.eventCursor = raw.eventCursor
  state.itemsById.clear()
  state.emittedUserIds.clear()
  for (const item of raw.timeline?.items ?? []) {
    if (!item?.id) continue
    state.itemsById.set(item.id, item)
    if (item.type === 'message' && (item.role ?? '').toLowerCase() === 'user') {
      state.emittedUserIds.add(item.id)
    }
  }
  state.noticesById.clear()
  for (const n of raw.notices ?? []) {
    if (n?.noticeId) state.noticesById.set(n.noticeId, n)
  }
  emitApprovalsFromWatch(state, creds.runtimeName || creds.runtimeType)
  if (state.sessionMeta) {
    state.onEvent({
      type: 'session_updated',
      accountId: state.accountId,
      session: state.sessionMeta
    })
  }
}

async function connectWatchSocket(state: SessionWatchState): Promise<void> {
  if (state.closed) return
  let creds: LinkHarnessCredentials
  try {
    creds = await requireCredentials(state.accountId)
  } catch {
    return
  }
  if (state.closed) return

  const runtimeLabel = creds.runtimeName || creds.runtimeType

  try {
    if (!state.eventCursor) {
      await seedWatchFromSnapshot(state, creds)
    } else {
      // Recover missed events since last cursor before re-attaching WS.
      const rec = await apiRequest<RawEventRecoveryResponse>(
        creds.serverUrl,
        `/sessions/${encodeURIComponent(state.sessionId)}/events`,
        { token: creds.accessToken, query: { after: state.eventCursor } }
      ).catch(() => ({ snapshotRequired: true }) as RawEventRecoveryResponse)
      if (state.closed) return
      if (rec.snapshotRequired) {
        await seedWatchFromSnapshot(state, creds)
      } else {
        if (rec.nextCursor) state.eventCursor = rec.nextCursor
        for (const ev of rec.events ?? []) {
          applyWatchEnvelope(state, ev, runtimeLabel)
        }
      }
    }
    if (state.closed) return

    const ticketRes = await apiRequest<{ ticket: string }>(creds.serverUrl, '/ws-ticket', {
      method: 'POST',
      token: creds.accessToken,
      body: {
        clientId: state.clientId,
        scope: { sessionId: state.sessionId, dashboard: false }
      }
    })
    if (state.closed) return
    const wsUrl = buildLinkHarnessSessionWsUrl(creds.serverUrl, state.sessionId, ticketRes.ticket)
    const ws = new WebSocket(wsUrl)
    state.ws = ws
    state.lastFrameAt = Date.now()

    ws.on('open', () => {
      if (state.closed) {
        ws.close()
        return
      }
      state.reconnectAttempt = 0
      state.lastFrameAt = Date.now()
      state.onEvent({ type: 'status', accountId: state.accountId, status: 'online' })

      if (state.watchdogTimer) clearInterval(state.watchdogTimer)
      state.watchdogTimer = setInterval(() => {
        if (state.closed) return
        if (Date.now() - state.lastFrameAt >= WS_HEARTBEAT_TIMEOUT_MS) {
          try {
            ws.terminate()
          } catch {
            /* ignore */
          }
        }
      }, WS_WATCHDOG_INTERVAL_MS)
    })

    ws.on('message', (data) => {
      if (state.closed) return
      state.lastFrameAt = Date.now()
      const rawText = typeof data === 'string' ? data : data.toString('utf8')
      let parsed: RawEventEnvelope
      try {
        parsed = JSON.parse(rawText) as RawEventEnvelope
      } catch {
        return
      }
      if (parsed.type === 'keepalive') return
      applyWatchEnvelope(state, parsed, runtimeLabel, () => {
        void seedWatchFromSnapshot(state, creds).catch(() => undefined)
      })
    })

    const scheduleReconnect = () => {
      if (state.closed) return
      cleanupWatchTimers(state)
      closeWatchSocket(state)
      const delay = Math.min(
        WS_RECONNECT_BASE_MS * Math.pow(2, state.reconnectAttempt),
        WS_RECONNECT_MAX_MS
      )
      state.reconnectAttempt += 1
      state.reconnectTimer = setTimeout(() => {
        void connectWatchSocket(state)
      }, delay)
    }

    ws.on('close', scheduleReconnect)
    ws.on('error', () => {
      // `close` event follows `error` and schedules reconnect.
    })
  } catch (err) {
    if (state.closed) return
    if (err instanceof LinkHarnessHttpError && (err.status === 401 || err.status === 403)) {
      state.onEvent({
        type: 'status',
        accountId: state.accountId,
        status: 'offline',
        detail: 'Link Harness 登录已失效'
      })
      return
    }
    const delay = Math.min(
      WS_RECONNECT_BASE_MS * Math.pow(2, state.reconnectAttempt),
      WS_RECONNECT_MAX_MS
    )
    state.reconnectAttempt += 1
    state.reconnectTimer = setTimeout(() => {
      void connectWatchSocket(state)
    }, delay)
  }
}

export function watchLinkHarnessSession(
  accountId: string,
  sessionId: string,
  onEvent: EventEmitter
): { ok: true; sessionId: string } {
  const existing = activeWatches.get(accountId)
  if (existing && !existing.closed && existing.sessionId === sessionId) {
    existing.onEvent = onEvent
    return { ok: true, sessionId }
  }
  unwatchLinkHarnessSession(accountId)

  const state: SessionWatchState = {
    accountId,
    sessionId,
    clientId: `botloft_${randomUUID().slice(0, 12)}`,
    closed: false,
    ws: null,
    watchdogTimer: null,
    reconnectTimer: null,
    reconnectAttempt: 0,
    lastFrameAt: Date.now(),
    eventCursor: null,
    sessionMeta: null,
    itemsById: new Map(),
    noticesById: new Map(),
    emittedUserIds: new Set(),
    lastAssistantTextById: new Map(),
    onEvent
  }
  activeWatches.set(accountId, state)
  void connectWatchSocket(state)
  return { ok: true, sessionId }
}

/** Updates stored config (e.g. switching bound connector/runtime/cwd) without re-entering credentials. */
export type LinkHarnessConfigPatch = Partial<LinkHarnessConfig>
