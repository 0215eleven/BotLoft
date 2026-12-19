/**
 * Pure protocol helpers for Link Harness `/api/v2` + WebSocket integration.
 *
 * Covers:
 * - Server URL normalization & WebSocket URL derivation
 * - PBKDF2-SHA256 password verifier derivation matching Link Harness server
 * - Timeline item parsing into BotLoft ChatMessage + MuseToolCallView structures
 * - Runtime notice <-> BotLoft MuseApproval mapping
 * - Session matching for connector/runtime scoped bots
 */
import { pbkdf2Sync } from 'node:crypto'
import type { MuseToolCallView } from '@shared/ipc'
import type { ApprovalDecision, MuseApproval, MuseApprovalOption } from '@shared/museApprovals'
import {
  LINK_HARNESS_DEFAULT_URL,
  type LinkHarnessChatMessage,
  type LinkHarnessNotice,
  type LinkHarnessSession,
  type LinkHarnessTimelineItem
} from '@shared/linkHarness'

export const LINK_HARNESS_PBKDF2_ITERATIONS = 120_000
export const LINK_HARNESS_VERIFIER_BYTES = 32
const APPROVAL_ID_PREFIX = 'lh::'

/**
 * Normalizes a Link Harness server origin (`https://...` or loopback `http://...`),
 * stripping trailing slashes and any accidental `/api/v2` suffix.
 */
export function normalizeLinkHarnessServerUrl(raw?: string | null): string {
  const candidate = (raw ?? '').trim() || LINK_HARNESS_DEFAULT_URL
  let url: URL
  try {
    url = new URL(candidate)
  } catch {
    throw new Error('Link Harness 服务器地址格式无效，请输入完整的 https:// 地址')
  }
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)
  if (
    (url.protocol !== 'https:' && !(url.protocol === 'http:' && loopback)) ||
    url.username ||
    url.password ||
    url.search ||
    url.hash
  ) {
    throw new Error('Link Harness 地址需要 HTTPS（或本机 localhost HTTP）')
  }
  const cleanPath = url.pathname.replace(/\/+$/, '').replace(/\/api\/v2$/i, '')
  return `${url.origin}${cleanPath}`
}

/** Builds a `/api/v2/...` URL on the normalized Link Harness server. */
export function buildLinkHarnessApiUrl(serverUrl: string, path: string): string {
  const base = normalizeLinkHarnessServerUrl(serverUrl)
  const normalizedPath = path.startsWith('/') ? path : `/${path}`
  if (normalizedPath === '/api/v2' || normalizedPath.startsWith('/api/v2/')) {
    return `${base}${normalizedPath}`
  }
  return `${base}/api/v2${normalizedPath}`
}

/** Builds the WebSocket URL (`ws:` / `wss:`) for a session stream. */
export function buildLinkHarnessSessionWsUrl(serverUrl: string, sessionId: string, ticket: string): string {
  const httpUrl = new URL(
    buildLinkHarnessApiUrl(serverUrl, `/sessions/${encodeURIComponent(sessionId)}/ws`)
  )
  httpUrl.protocol = httpUrl.protocol === 'https:' ? 'wss:' : 'ws:'
  httpUrl.searchParams.set('ticket', ticket)
  return httpUrl.toString()
}

/**
 * Derives the exact `passwordVerifier` expected by `POST /api/v2/auth/login`:
 * PBKDF2-HMAC-SHA256(password, salt, 120_000 iterations, 32 bytes), base64url no padding.
 */
export function deriveLinkHarnessPasswordVerifier(password: string, salt: string): string {
  const derived = pbkdf2Sync(
    Buffer.from(password, 'utf8'),
    Buffer.from(salt, 'utf8'),
    LINK_HARNESS_PBKDF2_ITERATIONS,
    LINK_HARNESS_VERIFIER_BYTES,
    'sha256'
  )
  return derived.toString('base64url')
}

function asRecord(v: unknown): Record<string, unknown> | undefined {
  return v && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, unknown>) : undefined
}

function nonEmptyString(v: unknown): string | undefined {
  return typeof v === 'string' && v.trim() ? v : undefined
}

export function parseIsoTimestamp(raw?: string | null): number {
  if (!raw) return Date.now()
  const ms = Date.parse(raw)
  return Number.isFinite(ms) ? ms : Date.now()
}

export function extractTimelineMessageText(item: LinkHarnessTimelineItem): string {
  const content = asRecord(item.content)
  if (!content) return ''
  for (const key of ['text', 'content', 'message', 'rawText']) {
    const val = content[key]
    if (typeof val === 'string' && val.length > 0) return val
  }
  if (Array.isArray(content.parts)) {
    const joined = content.parts
      .map((part) => {
        if (typeof part === 'string') return part
        const obj = asRecord(part)
        return typeof obj?.text === 'string' ? obj.text : ''
      })
      .filter(Boolean)
      .join('\n')
    if (joined) return joined
  }
  return ''
}

function mapToolStatus(status: string | undefined): MuseToolCallView['status'] {
  switch ((status ?? '').toLowerCase()) {
    case 'pending':
    case 'running':
    case 'waiting_approval':
      return 'running'
    case 'failed':
    case 'cancelled':
    case 'interrupted':
      return 'errored'
    default:
      return 'completed'
  }
}

function summarizeValue(val: unknown, maxLen = 140): string | undefined {
  if (typeof val === 'string') {
    const trimmed = val.trim()
    if (!trimmed) return undefined
    return trimmed.length > maxLen ? `${trimmed.slice(0, maxLen - 1)}…` : trimmed
  }
  if (val && typeof val === 'object') {
    const rec = val as Record<string, unknown>
    for (const key of ['command', 'cmd', 'path', 'file_path', 'filePath', 'query', 'url', 'pattern', 'summary', 'description']) {
      const s = nonEmptyString(rec[key])
      if (s) return s.length > maxLen ? `${s.slice(0, maxLen - 1)}…` : s
    }
    try {
      const json = JSON.stringify(val)
      if (json && json !== '{}' && json !== '[]') {
        return json.length > maxLen ? `${json.slice(0, maxLen - 1)}…` : json
      }
    } catch {
      return undefined
    }
  }
  return undefined
}

export function timelineItemToToolCall(item: LinkHarnessTimelineItem): MuseToolCallView | null {
  const content = asRecord(item.content) ?? {}
  if (item.type === 'tool') {
    const name =
      nonEmptyString(content.name) ??
      nonEmptyString(content.toolName) ??
      nonEmptyString(content.title) ??
      'Tool'
    const summary =
      summarizeValue(content.summary) ??
      summarizeValue(content.input) ??
      summarizeValue(content.output)
    return {
      id: item.id,
      name,
      toolType: 'tool',
      status: mapToolStatus(item.status),
      ...(summary ? { summary } : {})
    }
  }
  if (item.type === 'file_change') {
    const path = nonEmptyString(content.path) ?? 'file'
    const action = nonEmptyString(content.action) ?? 'edit'
    return {
      id: item.id,
      name: `File · ${action}`,
      toolType: 'file_change',
      status: mapToolStatus(item.status),
      summary: path
    }
  }
  if (item.type === 'reasoning') {
    const summary =
      summarizeValue(content.summary, 180) ?? summarizeValue(content.text, 180)
    if (!summary) return null
    return {
      id: item.id,
      name: 'Thinking',
      toolType: 'thought',
      status: mapToolStatus(item.status),
      summary
    }
  }
  return null
}

/**
 * Converts sorted Link Harness timeline items into BotLoft chat messages.
 *
 * - User messages become `{ role: 'user' }`.
 * - Assistant messages become `{ role: 'bot' }` with any preceding reasoning/tool/file_change
 *   items in the same turn attached as `tools`.
 * - If a turn is currently running tools without an assistant text bubble yet, emits a
 *   synthetic in-progress bot message carrying those `tools` so Desktop & iOS show live progress.
 */
export function timelineItemsToChatMessages(
  rawItems: readonly LinkHarnessTimelineItem[]
): LinkHarnessChatMessage[] {
  const items = [...rawItems]
    .filter((item) => item.status !== 'hidden')
    .sort((a, b) => (a.orderSeq !== b.orderSeq ? a.orderSeq - b.orderSeq : a.updatedSeq - b.updatedSeq))

  const messages: LinkHarnessChatMessage[] = []
  let pendingTools: MuseToolCallView[] = []
  let pendingToolTimestamp: number | undefined
  let pendingToolId: string | undefined

  const flushPendingToolsAsMessage = () => {
    if (pendingTools.length === 0) return
    messages.push({
      id: pendingToolId ? `lh_tools_${pendingToolId}` : `lh_tools_${messages.length}`,
      role: 'bot',
      text: '',
      createdAt: pendingToolTimestamp ?? Date.now(),
      tools: pendingTools
    })
    pendingTools = []
    pendingToolTimestamp = undefined
    pendingToolId = undefined
  }

  for (const item of items) {
    if (item.type === 'message') {
      const text = extractTimelineMessageText(item)
      const role = (item.role ?? '').toLowerCase()
      if (role === 'user') {
        flushPendingToolsAsMessage()
        if (!text.trim()) continue
        messages.push({
          id: item.id,
          role: 'user',
          text,
          createdAt: parseIsoTimestamp(item.createdAt)
        })
      } else if (role === 'assistant' || role === '' || role === 'system') {
        if (!text.trim() && pendingTools.length === 0) continue
        const tools = pendingTools.length > 0 ? pendingTools : undefined
        pendingTools = []
        pendingToolTimestamp = undefined
        pendingToolId = undefined
        messages.push({
          id: item.id,
          role: 'bot',
          text,
          createdAt: parseIsoTimestamp(item.createdAt),
          ...(tools ? { tools } : {})
        })
      }
      continue
    }

    const tool = timelineItemToToolCall(item)
    if (tool) {
      pendingTools.push(tool)
      if (!pendingToolTimestamp) pendingToolTimestamp = parseIsoTimestamp(item.createdAt)
      if (!pendingToolId) pendingToolId = item.id
      continue
    }

    if (item.type === 'turn.end') {
      flushPendingToolsAsMessage()
    }
  }

  // Attach any trailing in-flight tools so active work is visible during streaming
  if (pendingTools.length > 0) {
    const last = messages[messages.length - 1]
    if (last && last.role === 'bot') {
      last.tools = [...(last.tools ?? []), ...pendingTools]
    } else {
      flushPendingToolsAsMessage()
    }
  }

  return messages
}

export function encodeLinkHarnessApprovalId(sessionId: string, noticeId: string): string {
  return `${APPROVAL_ID_PREFIX}${encodeURIComponent(sessionId)}::${encodeURIComponent(noticeId)}`
}

export function decodeLinkHarnessApprovalId(
  approvalId: string
): { sessionId: string; noticeId: string } | null {
  if (!approvalId.startsWith(APPROVAL_ID_PREFIX)) return null
  const rest = approvalId.slice(APPROVAL_ID_PREFIX.length)
  const sep = rest.indexOf('::')
  if (sep <= 0) return null
  try {
    const sessionId = decodeURIComponent(rest.slice(0, sep))
    const noticeId = decodeURIComponent(rest.slice(sep + 2))
    if (!sessionId || !noticeId) return null
    return { sessionId, noticeId }
  } catch {
    return null
  }
}

function mapNoticeActionIdToDecision(actionId: string): ApprovalDecision | null {
  const lower = actionId.toLowerCase()
  if (lower === 'approve' || lower === 'allow' || lower === 'allow_once' || lower === 'accept') {
    return 'allow_once'
  }
  if (lower === 'approve_for_session' || lower === 'allow_session' || lower === 'accept_for_session') {
    return 'allow_session'
  }
  if (lower === 'approve_always' || lower === 'allow_always') {
    return 'allow_always'
  }
  if (lower === 'reject' || lower === 'deny' || lower === 'cancel' || lower === 'decline') {
    return 'deny'
  }
  return null
}

/**
 * Maps a BotLoft `ApprovalDecision` back to the exact Link Harness notice `actionId`.
 */
export function resolveLinkHarnessNoticeActionId(
  decision: ApprovalDecision,
  notice?: LinkHarnessNotice
): string {
  const actions = notice?.actions ?? []
  if (actions.length > 0) {
    const exact = actions.find((a) => mapNoticeActionIdToDecision(a.actionId) === decision)
    if (exact) return exact.actionId
    if (decision === 'allow_always' || decision === 'allow_session') {
      const allowFallback = actions.find(
        (a) =>
          mapNoticeActionIdToDecision(a.actionId) === 'allow_session' ||
          mapNoticeActionIdToDecision(a.actionId) === 'allow_once'
      )
      if (allowFallback) return allowFallback.actionId
    }
    if (decision === 'deny' || decision === 'deny_always') {
      const denyFallback = actions.find((a) => mapNoticeActionIdToDecision(a.actionId) === 'deny')
      if (denyFallback) return denyFallback.actionId
    }
  }
  switch (decision) {
    case 'allow_once':
      return 'approve'
    case 'allow_session':
    case 'allow_always':
      return 'approve_for_session'
    case 'deny':
    case 'deny_always':
    default:
      return 'reject'
  }
}

/**
 * Converts open, response-required Link Harness runtime notices into BotLoft `MuseApproval` items.
 */
export function noticesToApprovals(
  notices: readonly LinkHarnessNotice[],
  sessionId: string,
  runtimeLabel?: string
): MuseApproval[] {
  const result: MuseApproval[] = []
  for (const notice of notices) {
    if (!notice.responseRequired) continue
    if (notice.status !== 'open' && notice.status !== 'pending') continue

    const decisionOptions: ApprovalDecision[] = []
    const decisionOptionDetails: MuseApprovalOption[] = []
    for (const action of notice.actions ?? []) {
      const kind = mapNoticeActionIdToDecision(action.actionId)
      if (!kind) continue
      if (!decisionOptions.includes(kind)) decisionOptions.push(kind)
      decisionOptionDetails.push({
        kind,
        label: action.label || undefined,
        scope: action.actionId
      })
    }

    const context = asRecord(notice.context)
    const commandText =
      summarizeValue(context?.command, 260) ??
      summarizeValue(context?.path, 260) ??
      summarizeValue(notice.message, 260)
    const detailParts = [notice.message?.trim(), commandText && commandText !== notice.message?.trim() ? commandText : undefined]
      .filter((v): v is string => Boolean(v))

    result.push({
      id: encodeLinkHarnessApprovalId(notice.sessionId || sessionId, notice.noticeId),
      status: 'pending',
      title: notice.title || `${runtimeLabel ?? 'Link Harness'} 请求审批`,
      hasExplicitTitle: Boolean(notice.title),
      detail: detailParts.join('\n') || undefined,
      approvalType: notice.interactionType ?? notice.type ?? 'approval',
      host: runtimeLabel,
      ...(decisionOptions.length > 0 ? { decisionOptions, decisionOptionDetails } : {}),
      raw: notice
    })
  }
  return result
}

/** Filters sessions belonging to a specific configured connector and runtime. */
export function filterLinkHarnessSessions(
  sessions: readonly LinkHarnessSession[],
  filter: { connectorId?: string; runtimeType?: string; runtimeId?: string }
): LinkHarnessSession[] {
  const targetConnector = filter.connectorId?.trim()
  const targetRuntimeType = filter.runtimeType?.trim().toLowerCase()
  const targetRuntimeId = filter.runtimeId?.trim()

  return sessions
    .filter((s) => {
      if (s.archived) return false
      if (targetConnector && s.connectorId !== targetConnector) return false
      if (targetRuntimeId) {
        const effId = s.runtimeId || s.runtime
        if (effId === targetRuntimeId) return true
        // Fall back to runtimeType match if runtimeId is simply the runtime type name
        if (targetRuntimeType && (s.runtimeType?.toLowerCase() === targetRuntimeType || s.runtime.toLowerCase() === targetRuntimeType)) {
          return true
        }
        return false
      }
      if (targetRuntimeType) {
        const sType = (s.runtimeType || s.runtime || '').toLowerCase()
        return sType === targetRuntimeType
      }
      return true
    })
    .sort((a, b) => {
      const ta = parseIsoTimestamp(a.sortAt ?? a.lastActivityAt ?? a.lastItemAt ?? a.createdAt)
      const tb = parseIsoTimestamp(b.sortAt ?? b.lastActivityAt ?? b.lastItemAt ?? b.createdAt)
      return tb - ta
    })
}

export function isLinkHarnessRuntimeBusy(status?: string | null): boolean {
  const lower = (status ?? '').toLowerCase()
  return lower === 'running' || lower === 'busy' || lower === 'starting' || lower === 'streaming'
}
