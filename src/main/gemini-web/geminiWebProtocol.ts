/**
 * Pure protocol layer for Gemini Web (`https://gemini.google.com/`).
 *
 * Speaks BardChatUi's own bootstrap (`WIZ_global_data` + `AF_initDataCallback`)
 * and separate StreamGenerate and batchexecute transports, authenticated
 * with Google first-party cookies + SAPISIDHASH.
 *
 * Zero Electron imports so every parser, encoder, and stream accumulator is
 * unit-testable with recorded-shape fixtures.
 */

import type { GeminiSearchWidget } from '@shared/gemini'
import type { MuseMediaPartView, MuseToolCallView } from '@shared/ipc'
import {
  buildSapisidAuthHeader,
  googleAuthUserFromUrl,
  mergeGoogleCookies
} from '../googleFirstPartyAuth'

export const GEMINI_WEB_ORIGIN = 'https://gemini.google.com'
export const GEMINI_WEB_APP_PATH = '/app'
export const GEMINI_WEB_APP_URL = `${GEMINI_WEB_ORIGIN}${GEMINI_WEB_APP_PATH}`
export const GEMINI_WEB_BATCH_EXECUTE_PATH = '/_/BardChatUi/data/batchexecute'
const STREAM_GENERATE_PATH = '/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate'

export const GEMINI_WEB_COOKIE_ORIGINS = [
  'https://accounts.google.com',
  'https://www.google.com',
  GEMINI_WEB_ORIGIN,
  'https://content-push.googleapis.com'
] as const

const ALLOWED_DOMAINS = [
  'gemini.google.com',
  'google.com',
  'googleusercontent.com',
  'gstatic.com',
  'googleapis.com',
  'youtube.com',
  'chromiumapp.org'
] as const

export const GEMINI_WEB_RPC_IDS = {
  GET_USER_STATUS: 'otAQ7b',
  LIST_CONVERSATIONS: 'MaZiqc',
  GET_CONVERSATION: 'hNvQHb',
  RENAME_CONVERSATION: 'z6a0Od',
  DELETE_CONVERSATION: 'ST9vvd'
} as const

export interface GeminiWebModelOption {
  id: string
  displayName: string
  description?: string
  category?: string
  capacity: number
  capacityField: 12 | 13
  modelNumber: number
}

export interface GeminiWebUploadedAttachment {
  uploadedPath: string
  filename: string
}

export interface GeminiWebUserProfile {
  email?: string
  displayName?: string
  planDisplayName?: string
}

export interface GeminiWebBootstrap {
  signedIn: boolean
  atToken?: string
  buildLabel?: string
  sessionId?: string
  serverRevision?: string
  outerPath?: string
  authUser?: string
  uploadPushId?: string
  uploadClientPctx?: string
  profile: GeminiWebUserProfile
  conversations: GeminiWebConversationSummary[]
  initData: Array<{ key?: string; data: unknown }>
}

export interface GeminiWebConversationSummary {
  conversationId: string
  title: string
  updatedAtMs: number
  createdAtMs?: number
  messageCount?: number
  gemId?: string
  pinned?: boolean
}

export interface GeminiWebTurnCursor {
  conversationId: string
  responseId: string
  candidateId: string
}

export interface GeminiWebTranscriptMessage {
  id: string
  role: 'user' | 'assistant'
  text: string
  createdAt: number
  thought?: string
  tools?: MuseToolCallView[]
  media?: MuseMediaPartView[]
  richWidgets?: GeminiSearchWidget[]
}

export interface GeminiWebConversationTranscript {
  conversationId: string
  title?: string
  messages: GeminiWebTranscriptMessage[]
  lastTurn?: GeminiWebTurnCursor
}

export interface GeminiWebTurnSnapshot {
  conversationId: string
  responseId: string
  candidateId: string
  text: string
  thought?: string
  tools: MuseToolCallView[]
  media: MuseMediaPartView[]
  richWidgets: GeminiSearchWidget[]
}

export type GeminiWebTurnEvent = import('@shared/ipc').GeminiWebMainEvent & {
  error?: { status: number; message: string }
}

function matchesHostSuffix(hostname: string, domain: string): boolean {
  return hostname === domain || hostname.endsWith(`.${domain}`)
}

export function isAllowedGeminiWebUrl(url: string): boolean {
  if (!url || url === 'about:blank') return true
  try {
    const u = new URL(url)
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return false
    const host = u.hostname.toLowerCase()
    return ALLOWED_DOMAINS.some((domain) => matchesHostSuffix(host, domain))
  } catch {
    return false
  }
}

export function isGeminiWebAppUrl(url: string): boolean {
  try {
    const u = new URL(url)
    if (u.origin !== GEMINI_WEB_ORIGIN) return false
    return u.pathname === '/' || u.pathname.startsWith('/app') || u.pathname.startsWith('/gem/') || /^\/u\/\d+\//.test(u.pathname)
  } catch {
    return false
  }
}

export function geminiWebAuthUserFromUrl(rawUrl: string): string | undefined {
  return googleAuthUserFromUrl(rawUrl, [GEMINI_WEB_ORIGIN, 'https://accounts.google.com', 'https://content-push.googleapis.com'])
}

export function buildGeminiWebSapisidHeader(
  cookies: ReadonlyArray<{ name: string; value: string }>,
  nowSec?: number
): string | null {
  return buildSapisidAuthHeader(cookies, GEMINI_WEB_ORIGIN, nowSec)
}

export const mergeGeminiWebCookies = mergeGoogleCookies

export function geminiWebAppUrl(conversationId?: string, authUser?: string, gemId?: string): string {
  const base = authUser && authUser !== '0'
    ? `${GEMINI_WEB_ORIGIN}/u/${encodeURIComponent(authUser)}`
    : GEMINI_WEB_ORIGIN
  const path = gemId
    ? `/gem/${encodeURIComponent(gemId)}`
    : conversationId
      ? `${GEMINI_WEB_APP_PATH}/${encodeURIComponent(conversationId)}`
      : GEMINI_WEB_APP_PATH
  const url = new URL(base + path)
  if (authUser && authUser !== '0') url.searchParams.set('authuser', authUser)
  return url.href
}

// --- Safe JS literal parser for WIZ_global_data & AF_initDataCallback (no eval) ---

const MAX_LITERAL_CHARS = 16 * 1024 * 1024

export function parseJsLiteral(source: string, start = 0): { value: unknown; end: number } {
  if (source.length - start > MAX_LITERAL_CHARS) throw new Error('Gemini Web bootstrap literal too large')
  let i = start

  const skipWs = () => {
    while (i < source.length && /\s/.test(source[i]!)) i++
  }

  const parseString = (quote: string): string => {
    i++
    let out = ''
    while (i < source.length) {
      const ch = source[i++]!
      if (ch === quote) return out
      if (ch !== '\\') {
        out += ch
        continue
      }
      const esc = source[i++]
      if (esc === undefined) break
      switch (esc) {
        case 'n': out += '\n'; break
        case 'r': out += '\r'; break
        case 't': out += '\t'; break
        case 'b': out += '\b'; break
        case 'f': out += '\f'; break
        case 'v': out += '\v'; break
        case '0': out += '\0'; break
        case '\n': break
        case '\r': if (source[i] === '\n') i++; break
        case 'x': {
          const hex = source.slice(i, i + 2)
          if (/^[0-9a-fA-F]{2}$/.test(hex)) { out += String.fromCharCode(parseInt(hex, 16)); i += 2 }
          else out += 'x'
          break
        }
        case 'u': {
          if (source[i] === '{') {
            const close = source.indexOf('}', i + 1)
            const hex = close > 0 ? source.slice(i + 1, close) : ''
            if (/^[0-9a-fA-F]+$/.test(hex)) { out += String.fromCodePoint(parseInt(hex, 16)); i = close + 1 }
            else out += 'u'
          } else {
            const hex = source.slice(i, i + 4)
            if (/^[0-9a-fA-F]{4}$/.test(hex)) { out += String.fromCharCode(parseInt(hex, 16)); i += 4 }
            else out += 'u'
          }
          break
        }
        default: out += esc
      }
    }
    throw new Error('Unterminated string in Gemini Web bootstrap')
  }

  const parseValue = (): unknown => {
    skipWs()
    const ch = source[i]
    if (ch === '"' || ch === "'") return parseString(ch)
    if (ch === '[') {
      i++
      const arr: unknown[] = []
      for (;;) {
        skipWs()
        if (i >= source.length) throw new Error('Unterminated array in Gemini Web bootstrap')
        if (source[i] === ']') { i++; return arr }
        if (source[i] === ',') { arr.push(null); i++; continue }
        arr.push(parseValue())
        skipWs()
        if (source[i] === ',') { i++; continue }
        if (source[i] === ']') { i++; return arr }
        throw new Error('Invalid array separator in Gemini Web bootstrap')
      }
    }
    if (ch === '{') {
      i++
      const obj: Record<string, unknown> = {}
      for (;;) {
        skipWs()
        if (i >= source.length) throw new Error('Unterminated object in Gemini Web bootstrap')
        if (source[i] === '}') { i++; return obj }
        let key: string
        if (source[i] === '"' || source[i] === "'") key = parseString(source[i]!)
        else {
          const m = /^[A-Za-z_$][\w$]*/.exec(source.slice(i, i + 128))
          if (!m) throw new Error('Invalid object key in Gemini Web bootstrap')
          key = m[0]
          i += key.length
        }
        skipWs()
        if (source[i] !== ':') throw new Error('Expected colon in Gemini Web bootstrap')
        i++
        const fieldValue = parseValue()
        Object.defineProperty(obj, key, {
          value: fieldValue,
          enumerable: true,
          writable: true,
          configurable: true
        })
        skipWs()
        if (source[i] === ',') { i++; continue }
        if (source[i] === '}') { i++; return obj }
        throw new Error('Invalid object separator in Gemini Web bootstrap')
      }
    }
    if (source.startsWith('void 0', i)) { i += 6; return null }
    if (source.startsWith('undefined', i)) { i += 9; return undefined }
    if (source.startsWith('null', i)) { i += 4; return null }
    if (source.startsWith('true', i)) { i += 4; return true }
    if (source.startsWith('false', i)) { i += 5; return false }
    const num = /^-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?/.exec(source.slice(i, i + 64))
    if (num) {
      i += num[0].length
      return Number(num[0])
    }
    throw new Error('Unsupported token in Gemini Web bootstrap')
  }

  const value = parseValue()
  return { value, end: i }
}

function asArr(v: unknown): unknown[] | undefined {
  return Array.isArray(v) ? v : undefined
}

function asStr(v: unknown): string | undefined {
  return typeof v === 'string' ? v : undefined
}

function nonEmptyStr(v: unknown): string | undefined {
  const s = asStr(v)?.trim()
  return s || undefined
}

function parseTimestampMs(raw: unknown): number {
  const arr = asArr(raw)
  if (arr) {
    const sec = Number(arr[0])
    const sub = Number(arr[1] ?? 0)
    if (!Number.isFinite(sec) || sec <= 0) return 0
    const micros = Number.isFinite(sub) ? Math.floor(sub / 1000) : 0
    // [seconds, micros] or [seconds, nanos]
    const fracMs = Math.abs(sub) >= 1_000_000 ? Math.floor(sub / 1_000_000) : micros
    return Math.floor(sec * 1000 + fracMs)
  }
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 0) {
    return raw > 1e12 ? Math.floor(raw) : Math.floor(raw * 1000)
  }
  if (typeof raw === 'string' && /^\d+$/.test(raw)) {
    const n = Number(raw)
    if (Number.isFinite(n) && n > 0) return n > 1e12 ? Math.floor(n) : Math.floor(n * 1000)
  }
  return 0
}

function extractEmbeddedObject(
  html: string,
  marker: RegExp
): { value?: Record<string, unknown>; raw: string } | undefined {
  marker.lastIndex = 0
  const match = marker.exec(html)
  if (!match) return undefined
  const openBrace = html.indexOf('{', match.index + match[0].length - (match[0].endsWith('{') ? 1 : 0))
  if (openBrace < 0 || openBrace - match.index > 256) return undefined
  try {
    const parsed = parseJsLiteral(html, openBrace)
    return {
      value: parsed.value && typeof parsed.value === 'object' && !Array.isArray(parsed.value)
        ? parsed.value as Record<string, unknown>
        : undefined,
      raw: html.slice(openBrace, parsed.end)
    }
  } catch {
    return { raw: html.slice(openBrace, openBrace + 65_536) }
  }
}

function ownField(obj: Record<string, unknown>, key: string): unknown {
  return Object.hasOwn(obj, key) ? obj[key] : undefined
}

export function extractGeminiWebInitData(html: string, limit = 32): Array<{ key?: string; data: unknown }> {
  const out: Array<{ key?: string; data: unknown }> = []
  const marker = /AF_initDataCallback\s*\(/g
  let match: RegExpExecArray | null
  while (out.length < limit && (match = marker.exec(html))) {
    const brace = html.indexOf('{', match.index + match[0].length)
    if (brace < 0 || brace - match.index > 64) continue
    try {
      const { value, end } = parseJsLiteral(html, brace)
      marker.lastIndex = Math.max(marker.lastIndex, end)
      if (value && typeof value === 'object' && !Array.isArray(value) && Object.hasOwn(value, 'data')) {
        const record = value as Record<string, unknown>
        const key = nonEmptyStr(ownField(record, 'key'))
        out.push({ key, data: record.data })
      }
    } catch {
      marker.lastIndex = match.index + match[0].length
    }
  }
  return out
}

export function isGeminiWebSignInHtml(html: string, finalUrl?: string): boolean {
  if (finalUrl && /accounts\.google\.com\/(?:v3\/signin|signin|ServiceLogin|AccountChooser)/i.test(finalUrl)) {
    return true
  }
  // Signed-in Gemini pages also include a fallback ServiceLogin URL in their scripts.
  const markup = html.replace(/<script\b[^>]*>[\s\S]*?<\/script\s*>/gi, ' ')
  return /accounts\.google\.com\/ServiceLogin|Sign in to continue to Gemini|登录以继续使用 Gemini/i.test(markup)
}

export function extractGeminiWebBootstrap(html: string, sourceUrl: string = GEMINI_WEB_APP_URL): GeminiWebBootstrap {
  const wizBlock = extractEmbeddedObject(html, /(?:window\.)?WIZ_global_data\s*=\s*\{?/)
  const wiz = wizBlock?.value
  const fallbackSource = !wiz && wizBlock && !wizBlock.raw.includes('__proto__') ? wizBlock.raw : ''
  const fallbackField = (field: string) => fallbackSource ? matchJsonStringField(fallbackSource, field) : undefined
  const initData = extractGeminiWebInitData(html)
  const atToken = (wiz ? nonEmptyStr(ownField(wiz, 'SNlM0e')) : undefined) ?? fallbackField('SNlM0e')
  const buildLabel = (wiz ? nonEmptyStr(ownField(wiz, 'cfb2h')) : undefined) ?? fallbackField('cfb2h')
  const sessionId = wiz
    ? nonEmptyStr(ownField(wiz, 'FdrFJe')) ?? nonEmptyStr(ownField(wiz, 'qNYULb')) ?? nonEmptyStr(ownField(wiz, 'S06Grb'))
    : fallbackField('FdrFJe') ?? fallbackField('qNYULb')
  const outerPath = wiz ? nonEmptyStr(ownField(wiz, 'eptZe')) : undefined
  const uploadPushId = (wiz ? nonEmptyStr(ownField(wiz, 'qKIAYe')) : undefined) ?? fallbackField('qKIAYe')
  const uploadClientPctx = (wiz ? nonEmptyStr(ownField(wiz, 'Ylro7b')) : undefined) ?? fallbackField('Ylro7b')
  const rawProfile = wiz ? [ownField(wiz, 'opf0pb'), ownField(wiz, 'oPEP7c'), ownField(wiz, 'SDkWtc')] : []
  const email = rawProfile.map(nonEmptyStr).find((s): s is string => Boolean(s && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s))) ??
    extractEmailFromHtml(html)
  const displayName = email ? email.split('@')[0] : undefined
  const planDisplayName = extractPlanDisplayName(html)
  const signInPage = isGeminiWebSignInHtml(html, sourceUrl)
  const conversations = parseGeminiWebConversations(initData.map((d) => d.data)).conversations

  return {
    signedIn: !signInPage && Boolean(atToken),
    atToken,
    buildLabel,
    sessionId,
    serverRevision: buildLabel,
    outerPath,
    authUser: geminiWebAuthUserFromUrl(sourceUrl),
    uploadPushId,
    uploadClientPctx,
    profile: { email, displayName, planDisplayName },
    conversations,
    initData
  }
}

function matchJsonStringField(html: string, field: string): string | undefined {
  const re = new RegExp(`"${field}"\\s*:\\s*("(?:[^"\\\\]|\\\\.)*")`)
  const m = re.exec(html)
  if (!m) return undefined
  try {
    return nonEmptyStr(JSON.parse(m[1]!))
  } catch {
    return undefined
  }
}

function extractEmailFromHtml(html: string): string | undefined {
  const direct = /(?:data-email\s*=\s*["']|aria-label\s*=\s*["'][^"']*?)\b([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b/.exec(html)
  if (direct) return direct[1]
  return undefined
}

function extractPlanDisplayName(html: string): string | undefined {
  if (/Google AI Ultra/i.test(html)) return 'Google AI Ultra'
  if (/Google AI Pro|Gemini Advanced/i.test(html)) return 'Google AI Pro'
  return undefined
}

// --- batchexecute request builders ---

interface GeminiWebRequestOptions {
  bootstrap: Pick<GeminiWebBootstrap, 'sessionId' | 'buildLabel' | 'authUser'>
  authUser?: string
  requestId?: number
}

function requestUrl(path: string, opts: GeminiWebRequestOptions): URL {
  const url = new URL(GEMINI_WEB_ORIGIN + path)
  if (opts.bootstrap.sessionId) url.searchParams.set('f.sid', opts.bootstrap.sessionId)
  if (opts.bootstrap.buildLabel) url.searchParams.set('bl', opts.bootstrap.buildLabel)
  url.searchParams.set('hl', 'en')
  if (opts.requestId !== undefined) url.searchParams.set('_reqid', String(Math.max(100000, Math.floor(opts.requestId))))
  url.searchParams.set('rt', 'c')
  const authUser = opts.authUser ?? opts.bootstrap.authUser
  if (authUser) url.searchParams.set('authuser', authUser)
  return url
}

export function buildGeminiWebStreamUrl(opts: GeminiWebRequestOptions): string {
  return requestUrl(STREAM_GENERATE_PATH, opts).href
}

export function buildGeminiWebBatchexecuteUrl(opts: GeminiWebRequestOptions & {
  rpcId: string
  sourcePath?: string
}): string {
  const url = requestUrl(GEMINI_WEB_BATCH_EXECUTE_PATH, opts)
  url.searchParams.set('rpcids', opts.rpcId)
  url.searchParams.set('source-path', opts.sourcePath || GEMINI_WEB_APP_PATH)
  return url.href
}

export function buildBatchexecuteBody(
  calls: ReadonlyArray<{ rpcId: string; payload: unknown }>,
  atToken?: string
): string {
  const freq = calls.map((call) => [call.rpcId, JSON.stringify(call.payload ?? null), null, 'generic'])
  return buildGeminiWebForm([freq], atToken)
}

export function buildGeminiWebForm(payload: unknown[], atToken?: string): string {
  const params = new URLSearchParams()
  params.set('f.req', JSON.stringify(payload))
  if (atToken) params.set('at', atToken)
  return params.toString() + '&'
}

/** Positional slot indices in BardChatUi's `StreamGenerate` inner JSON payload array. */
export const STREAM_GENERATE_SLOTS = {
  /** `[promptText, 0, null, null, null, null, 0]` — prompt text and attachment tuple. */
  PROMPT_TUPLE: 0,
  /** `['en']` — UI locale tuple. */
  LOCALE_TUPLE: 1,
  /** `[conversationId, responseId, candidateId, ..., '']` — turn cursor tuple. */
  CURSOR_TUPLE: 2,
  /** `[1]` — client capability / feature flag vector. */
  CLIENT_FLAGS: 6,
  /** `1` — streaming response mode flag. */
  STREAM_MODE: 7,
  /** Optional Gem identifier when chatting inside `/gem/<id>`. */
  GEM_ID: 19
} as const

/** Default wire values for `StreamGenerate`, `MaZiqc` (list), and `hNvQHb` (get conversation). */
export const GEMINI_WEB_PAYLOAD_DEFAULTS = {
  STREAM_LOCALE: 'en',
  STREAM_CLIENT_FLAGS: [1] as readonly number[],
  STREAM_MODE: 1,
  LIST_MIN_PAGE_SIZE: 1,
  LIST_DEFAULT_PAGE_SIZE: 30,
  LIST_MAX_PAGE_SIZE: 100,
  /** Number of turns requested in `hNvQHb` (`GetConversation`). */
  GET_CONVERSATION_TURN_LIMIT: 30,
  /** Positional flag requesting model thought/status metadata in `hNvQHb`. */
  GET_CONVERSATION_INCLUDE_METADATA_FLAG: 1,
  /** Positional content-mode vector (`[1]` = standard markdown/rich parts). */
  GET_CONVERSATION_CONTENT_MODES: [1] as readonly number[],
  /** Positional format-flag vector (`[4]` = current web UI formatting). */
  GET_CONVERSATION_FORMAT_FLAGS: [4] as readonly number[],
  /** Positional sort/direction flag (`1` = newest-first turns). */
  GET_CONVERSATION_SORT_NEWEST_FIRST: 1
} as const

/** Positional slot indices for each turn row returned by `hNvQHb` (`GetConversation`). */
export const GET_CONVERSATION_TURN_SLOTS = {
  /** `[conversationId, responseId]` identifier pair. */
  IDS: 0,
  /** User prompt container (`row[USER_PROMPT][0]` holds `[promptText, ...]`). */
  USER_PROMPT: 2,
  /** Assistant candidate list container (`row[CANDIDATES][0]` holds candidates). */
  CANDIDATES: 3,
  /** Turn creation timestamp tuple `[seconds, nanos]`. */
  TIMESTAMP: 4
} as const

export function buildStreamGeneratePayload(opts: {
  text: string
  conversationId?: string
  responseId?: string
  candidateId?: string
  gemId?: string
  attachments?: ReadonlyArray<GeminiWebUploadedAttachment>
}): unknown[] {
  // StreamGenerate has a positional request body, without the batchexecute RPC envelope.
  const inner: unknown[] = []
  const attachmentTuple = opts.attachments && opts.attachments.length > 0
    ? opts.attachments.map((att) => [[att.uploadedPath, 1], att.filename])
    : null
  inner[STREAM_GENERATE_SLOTS.PROMPT_TUPLE] = [opts.text, 0, null, attachmentTuple, null, null, 0]
  inner[STREAM_GENERATE_SLOTS.LOCALE_TUPLE] = [GEMINI_WEB_PAYLOAD_DEFAULTS.STREAM_LOCALE]
  inner[STREAM_GENERATE_SLOTS.CURSOR_TUPLE] = [
    opts.conversationId || '',
    opts.responseId || '',
    opts.candidateId || '',
    null,
    null,
    null,
    null,
    null,
    null,
    ''
  ]
  inner[STREAM_GENERATE_SLOTS.CLIENT_FLAGS] = [...GEMINI_WEB_PAYLOAD_DEFAULTS.STREAM_CLIENT_FLAGS]
  inner[STREAM_GENERATE_SLOTS.STREAM_MODE] = GEMINI_WEB_PAYLOAD_DEFAULTS.STREAM_MODE
  if (opts.gemId) inner[STREAM_GENERATE_SLOTS.GEM_ID] = opts.gemId
  return [null, JSON.stringify(inner)]
}

/**
 * Computes BardChatUi's account capacity tuple `(capacity, capacityField)` from
 * `otAQ7b` (`GetUserStatus`) `status[16]` (tier flags) and `status[17]` (capability flags).
 */
export function computeGeminiWebCapacity(
  tierFlags: ReadonlyArray<number>,
  capabilityFlags: ReadonlyArray<number>
): { capacity: number; capacityField: 12 | 13 } {
  if (tierFlags.includes(21)) return { capacity: 1, capacityField: 13 }
  if (tierFlags.includes(22)) return { capacity: 2, capacityField: 13 }
  if (capabilityFlags.includes(115)) return { capacity: 4, capacityField: 12 }
  if (tierFlags.includes(16) || capabilityFlags.includes(106)) return { capacity: 3, capacityField: 12 }
  if (tierFlags.includes(8) || capabilityFlags.includes(19)) return { capacity: 2, capacityField: 12 }
  return { capacity: 1, capacityField: 12 }
}

function asIntArray(value: unknown): number[] {
  const arr = asArr(value)
  if (!arr) return []
  return arr.filter((item): item is number => typeof item === 'number' && Number.isFinite(item))
}

/**
 * Parses selectable models returned by `otAQ7b` (`GetUserStatus`).
 * `status[15]` carries model descriptors, while `status[16]` / `status[17]`
 * carry tier/capability flags required by the `x-goog-ext-525001261-jspb` header.
 */
export function parseGeminiWebModels(raw: unknown): GeminiWebModelOption[] {
  const status = asArr(raw)
  if (!status) return []
  const rawModels = asArr(status[15])
  if (!rawModels) return []
  const tierFlags = asIntArray(status[16])
  const capabilityFlags = asIntArray(status[17])
  const { capacity, capacityField } = computeGeminiWebCapacity(tierFlags, capabilityFlags)

  const seen = new Set<string>()
  const out: GeminiWebModelOption[] = []
  for (const item of rawModels) {
    const m = asArr(item)
    if (!m) continue
    const id = nonEmptyStr(m[0])
    if (!id || seen.has(id)) continue
    seen.add(id)
    const category = nonEmptyStr(m[1]) ?? nonEmptyStr(m[10])
    const displayName = nonEmptyStr(m[11]) ?? nonEmptyStr(m[19]) ?? category ?? id
    const description = nonEmptyStr(m[12]) ?? nonEmptyStr(m[2])
    const rawNumber = typeof m[17] === 'number' && Number.isFinite(m[17])
      ? Math.trunc(m[17])
      : typeof m[9] === 'number' && Number.isFinite(m[9])
        ? Math.trunc(m[9])
        : 1
    out.push({
      id,
      displayName,
      description,
      category,
      capacity,
      capacityField,
      modelNumber: rawNumber
    })
  }
  return out
}

/** Headers sent on `otAQ7b` (`GetUserStatus`) so Gemini returns the full selectable model list. */
export function buildGeminiWebUserStatusHeaders(): Record<string, string> {
  return {
    'x-goog-ext-525001261-jspb': '[1,null,null,null,null,null,null,null,[4,5,6,8]]',
    'x-goog-ext-73010989-jspb': '[0]'
  }
}

/**
 * Encodes a selected `GeminiWebModelOption` into BardChatUi's `StreamGenerate`
 * extension headers. Returns an empty object when no model is explicitly selected.
 */
export function buildGeminiWebModelHeaders(model?: GeminiWebModelOption | null): Record<string, string> {
  if (!model || !model.id.trim()) return {}
  const modelId = model.id.trim()
  const modelNumber = Number.isFinite(model.modelNumber) ? Math.trunc(model.modelNumber) : 1
  const capacity = Number.isFinite(model.capacity) ? Math.trunc(model.capacity) : 1
  const jspb: unknown[] = model.capacityField === 13
    ? [1, null, null, null, modelId, null, null, 0, [4, 5, 6, 8], null, null, null, capacity, null, null, modelNumber]
    : [1, null, null, null, modelId, null, null, 0, [4, 5, 6, 8], null, null, capacity, null, null, modelNumber]
  return {
    'x-goog-ext-525001261-jspb': JSON.stringify(jspb),
    'x-goog-ext-73010989-jspb': '[0]',
    'x-goog-ext-73010990-jspb': '[0,0,0]'
  }
}

export function buildListConversationsPayload(
  pageSize: number = GEMINI_WEB_PAYLOAD_DEFAULTS.LIST_DEFAULT_PAGE_SIZE,
  pageToken?: string
): unknown[] {
  const clampedPageSize = Math.max(
    GEMINI_WEB_PAYLOAD_DEFAULTS.LIST_MIN_PAGE_SIZE,
    Math.min(GEMINI_WEB_PAYLOAD_DEFAULTS.LIST_MAX_PAGE_SIZE, Math.floor(pageSize))
  )
  return [clampedPageSize, null, pageToken || null]
}

export function buildGetConversationPayload(
  conversationId: string,
  turnLimit: number = GEMINI_WEB_PAYLOAD_DEFAULTS.GET_CONVERSATION_TURN_LIMIT
): unknown[] {
  return [
    conversationId,
    turnLimit,
    null,
    GEMINI_WEB_PAYLOAD_DEFAULTS.GET_CONVERSATION_INCLUDE_METADATA_FLAG,
    [...GEMINI_WEB_PAYLOAD_DEFAULTS.GET_CONVERSATION_CONTENT_MODES],
    [...GEMINI_WEB_PAYLOAD_DEFAULTS.GET_CONVERSATION_FORMAT_FLAGS],
    null,
    GEMINI_WEB_PAYLOAD_DEFAULTS.GET_CONVERSATION_SORT_NEWEST_FIRST
  ]
}

export function buildRenameConversationPayload(conversationId: string, title: string): unknown[] {
  return [conversationId, title.trim()]
}

export function buildDeleteConversationPayload(conversationId: string): unknown[] {
  return [conversationId]
}

// --- Incremental batchexecute response framing ---

export type BatchexecuteEvent =
  | { kind: 'rpc'; rpcId: string; payload: unknown }
  | { kind: 'error'; code: number; rpcId?: string; message: string }

const XSSI_PREFIX = ")]}'"
const LENGTH_LINE_RE = /^[ \t]*(\d{1,9})[ \t]*\r?\n/
const PARTIAL_LENGTH_LINE_RE = /^[ \t]*\d{0,9}[ \t]*\r?$/
const MAX_HEADER_BUFFER_CHARS = 64

export class GeminiWebBatchexecuteParser {
  private buffer = ''
  private strippedXssi = false
  private sawFrame = false

  constructor(private readonly maxFrameChars = 8 * 1024 * 1024) {}

  push(chunk: string): BatchexecuteEvent[] {
    if (chunk) this.buffer += chunk
    const events: BatchexecuteEvent[] = []

    if (!this.strippedXssi) {
      if (this.buffer.length < XSSI_PREFIX.length && XSSI_PREFIX.startsWith(this.buffer.trimStart())) {
        return events
      }
      const trimmed = this.buffer.trimStart()
      if (trimmed.startsWith(XSSI_PREFIX)) {
        this.buffer = trimmed.slice(XSSI_PREFIX.length).replace(/^\r?\n+/, '')
      } else {
        this.buffer = trimmed
      }
      this.strippedXssi = true
    }

    for (;;) {
      this.buffer = this.buffer.replace(/^\s+/, '')
      if (!this.buffer) break
      const m = LENGTH_LINE_RE.exec(this.buffer)
      if (!m) {
        if (this.buffer.length <= MAX_HEADER_BUFFER_CHARS && PARTIAL_LENGTH_LINE_RE.test(this.buffer)) break
        throw new Error('Invalid Gemini Web batchexecute frame header')
      }
      const len = Number(m[1])
      if (len > this.maxFrameChars) throw new Error('Gemini Web batchexecute frame exceeds its size limit')
      const bodyStart = m[0].length
      // StreamGenerate counts the newline after the length and the one after the JSON.
      const framedEnd = bodyStart + len - (m[0].endsWith('\r\n') ? 2 : 1)
      const end = framedEnd > bodyStart && this.buffer[framedEnd - 1] === '\n' ? framedEnd : bodyStart + len
      if (this.buffer.length < end) break
      const rawFrame = this.buffer.slice(bodyStart, end)
      this.buffer = this.buffer.slice(end)
      this.sawFrame = true
      this.decodeFrame(rawFrame, events)
    }
    return events
  }

  private decodeFrame(rawFrame: string, events: BatchexecuteEvent[]): void {
    let parsed: unknown
    try {
      parsed = JSON.parse(rawFrame)
    } catch {
      // Some proxies count UTF-8 bytes instead of UTF-16 code units; recover up to the line end.
      const lineEnd = rawFrame.indexOf('\n')
      if (lineEnd > 0) {
        const recovered = rawFrame.slice(0, lineEnd)
        this.buffer = rawFrame.slice(lineEnd + 1) + this.buffer
        try {
          parsed = JSON.parse(recovered)
        } catch {
          throw new Error('Invalid JSON in Gemini Web batchexecute frame')
        }
      } else {
        throw new Error('Invalid JSON in Gemini Web batchexecute frame')
      }
    }
    const rows = asArr(parsed)
    if (!rows) return
    for (const row of rows) {
      const envelope = asArr(row)
      if (!envelope) continue
      if (envelope[0] === 'wrb.fr') {
        const rpcId = asStr(envelope[1]) ?? ''
        const inner = envelope[2]
        if (typeof inner === 'string') {
          try {
            events.push({ kind: 'rpc', rpcId, payload: JSON.parse(inner) })
          } catch {
            throw new Error('Invalid inner JSON in Gemini Web batchexecute response')
          }
        } else if (inner === null) {
          const status = Array.isArray(envelope[5]) ? envelope[5][0] : envelope[5]
          const code = typeof status === 'number' ? status : 0
          const reason = code ? ` (RPC ${code})` : ''
          events.push({ kind: 'error', code, rpcId, message: `Gemini Web ${rpcId || 'StreamGenerate'} returned no payload${reason}` })
        }
      } else if (envelope[0] === 'e' && typeof envelope[1] === 'number') {
        events.push({ kind: 'error', code: envelope[1], message: `Gemini Web batchexecute error ${envelope[1]}` })
      }
    }
  }

  finish(): BatchexecuteEvent[] {
    const trailing = this.buffer.trim() ? this.push('\n') : []
    if (this.buffer.trim()) throw new Error('Truncated Gemini Web batchexecute response')
    return trailing
  }

  get hasFrames(): boolean {
    return this.sawFrame
  }
}

// --- Media, thought, and tool extraction ---

export const GEMINI_WEB_MEDIA_HOSTS = [
  'googleusercontent.com',
  'ggpht.com',
  'gstatic.com',
  'storage.googleapis.com'
] as const

export function isAllowedGeminiWebMediaUrl(rawUrl: string): boolean {
  if (typeof rawUrl !== 'string' || !rawUrl.trim()) return false
  try {
    const url = new URL(rawUrl.trim())
    if (url.protocol !== 'https:' || url.username || url.password) return false
    const host = url.hostname.toLowerCase()
    return GEMINI_WEB_MEDIA_HOSTS.some((domain) => matchesHostSuffix(host, domain))
  } catch {
    return false
  }
}

function isHttpMediaUrl(value: unknown): value is string {
  return typeof value === 'string' && isAllowedGeminiWebMediaUrl(value)
}

function inferMimeFromUrl(url: string, name?: string): string {
  const target = (name || url).toLowerCase()
  if (/\.png(?:[?/=]|$)/.test(target) || /[=/.-]png(?:[?&=]|$)/.test(target)) return 'image/png'
  if (/\.webp(?:[?/=]|$)/.test(target) || /[=/.-]webp(?:[?&=]|$)/.test(target)) return 'image/webp'
  if (/\.gif(?:[?/=]|$)/.test(target)) return 'image/gif'
  if (/\.pdf(?:[?/=]|$)/.test(target)) return 'application/pdf'
  if (/\.(txt|md|csv|json|py|ts|js)(?:[?/=]|$)/.test(target)) return 'text/plain'
  return 'image/jpeg'
}

function looksLikeImageTuple(arr: unknown[]): boolean {
  const first = arr[0]
  if (!isHttpMediaUrl(first)) return false
  if (arr.length === 1) return true
  // Image tuples in BardChatUi carry [fullUrl, ...dims/metadata] or nested [[fullUrl, w, h], [thumbUrl, w, h]]
  return arr.slice(1, 4).some((v) => typeof v === 'number' || v === null || isHttpMediaUrl(v) || Array.isArray(v))
}

function collectMediaFromTree(
  node: unknown,
  media: Map<string, MuseMediaPartView>,
  depth = 0
): void {
  if (depth > 12 || node === null || node === undefined) return
  if (typeof node === 'string') return
  const arr = asArr(node)
  if (!arr) return

  if (looksLikeImageTuple(arr)) {
    const url = arr[0] as string
    const label = arr.slice(1).find((v): v is string => typeof v === 'string' && /^[\w .-]{1,120}\.(?:png|jpe?g|webp|gif|pdf)$/i.test(v))
    const mimeType = inferMimeFromUrl(url, label)
    if (!media.has(url)) {
      media.set(url, {
        kind: mimeType.startsWith('image/') ? 'image' : 'file',
        path: url,
        name: label || url.split('/').pop()?.split('?')[0] || 'image',
        mimeType
      })
    }
    return
  }

  // File attachment tuple: [fileId, fileName, mimeType, ...] or [[url], fileName, ...]
  if (arr.length >= 2 && typeof arr[1] === 'string' && /\.[A-Za-z0-9]{1,8}$/.test(arr[1])) {
    const name = arr[1]
    const url = arr.find(isHttpMediaUrl)
    const explicitMime = arr.find((v): v is string => typeof v === 'string' && /^[\w.+-]+\/[\w.+-]+$/.test(v))
    if (url || explicitMime) {
      const path = url || `geminiweb-file://${encodeURIComponent(name)}`
      if (!media.has(path)) {
        const mimeType = explicitMime ?? inferMimeFromUrl(path, name)
        media.set(path, {
          kind: mimeType.startsWith('image/') ? 'image' : 'file',
          path,
          name,
          mimeType
        })
      }
    }
  }

  for (const item of arr) collectMediaFromTree(item, media, depth + 1)
}

function collectThoughtFromCandidate(candidate: unknown[]): string | undefined {
  // Thought summary tuple in Gemini Web responses: [thoughtText, ...] under known thought slots
  // (fields 37/38/44 on the candidate wrapper, or [null, [text], ...] thought blocks).
  const thoughts: string[] = []
  for (const idx of [37, 38, 44]) {
    const slot = candidate[idx]
    const arr = asArr(slot)
    const text = nonEmptyStr(slot) ?? nonEmptyStr(arr?.[0])
    if (text && text.length > 1) thoughts.push(text)
  }
  return thoughts.length > 0 ? thoughts.join('\n\n') : undefined
}

function collectToolsFromCandidate(
  candidate: unknown[],
  conversationId: string,
  candidateId: string,
  done: boolean
): MuseToolCallView[] {
  const tools: MuseToolCallView[] = []
  const thought = collectThoughtFromCandidate(candidate)
  if (thought) {
    tools.push({
      id: `geminiweb_thought_${candidateId}`,
      name: 'Thinking',
      status: done ? 'completed' : 'running',
      summary: thought
    })
  }
  // Search / tool tuples: ["search_query" or "Google Search", ...] in tool metadata slots
  const seenQueries = new Set<string>()
  const walkToolMeta = (node: unknown, depth: number) => {
    if (depth > 8) return
    const arr = asArr(node)
    if (!arr) return
    if (arr.length >= 2 && typeof arr[0] === 'string' && arr[0].length >= 2 && arr[0].length <= 160) {
      const label = arr[0]
      const hasSearchLink = arr.some((v) => typeof v === 'string' && /^https?:\/\/(?:www\.)?google\.com\/search/i.test(v))
      const isToolTag = /^(?:Google Search|Searching|Search|Code execution|Python|Workspace|Gmail|Drive|Maps|YouTube)$/i.test(label)
      if ((hasSearchLink || isToolTag) && !seenQueries.has(label)) {
        seenQueries.add(label)
        tools.push({
          id: `geminiweb_tool_${candidateId}_${tools.length}`,
          name: isToolTag ? label : 'Google Search',
          status: done ? 'completed' : 'running',
          summary: isToolTag ? undefined : label
        })
        if (tools.length >= 16) return
      }
    }
    for (const item of arr) walkToolMeta(item, depth + 1)
  }
  for (const idx of [7, 8, 9, 12, 22, 23, 34]) {
    if (candidate[idx] !== undefined) walkToolMeta(candidate[idx], 0)
  }
  void conversationId
  return tools
}

function isTurnMetaTuple(value: unknown): value is unknown[] {
  const arr = asArr(value)
  if (!arr || arr.length < 2) return false
  const a = asStr(arr[0])
  const b = asStr(arr[1])
  const c = asStr(arr[2])
  return Boolean((a?.startsWith('c_') || a === '') && (b?.startsWith('r_') || b === '') && (c === undefined || c.startsWith('rc_') || c === ''))
}

function extractCandidateFromNode(node: unknown): {
  conversationId: string
  responseId: string
  candidateId: string
  createdAt: number
  text: string
  raw: unknown[]
} | null {
  const tuple = asArr(node)
  if (!tuple) return null
  // StreamGenerate shape: [[convId, respId, candId, ..., [sec, nanos]], [markdownText], ...]
  // (also tolerates a single-element wrapper [[[convId, respId, candId]], [markdownText], ...])
  const rawMeta = isTurnMetaTuple(tuple[0]) ? tuple[0]
    : Array.isArray(tuple[0]) && tuple[0].length === 1 && isTurnMetaTuple(tuple[0][0]) ? tuple[0][0]
      : undefined
  if (rawMeta) {
    const meta = rawMeta
    const parts = asArr(tuple[1])
    const text = typeof parts?.[0] === 'string' ? parts[0] : ''
    const ts = meta.slice(3).map(parseTimestampMs).find((n) => n > 0) ?? 0
    return {
      conversationId: asStr(meta[0]) || '',
      responseId: asStr(meta[1]) || '',
      candidateId: asStr(meta[2]) || '',
      createdAt: ts,
      text,
      raw: tuple
    }
  }
  // History / AF_initDataCallback candidate shape: [candId, [markdownText], ..., [sec, nanos], ...]
  const first = asStr(tuple[0])
  const parts = asArr(tuple[1])
  if (first?.startsWith('rc_') && parts && typeof parts[0] === 'string') {
    const ts = tuple.slice(2).map(parseTimestampMs).find((n) => n > 0) ?? 0
    return {
      conversationId: '',
      responseId: '',
      candidateId: first,
      createdAt: ts,
      text: parts[0],
      raw: tuple
    }
  }
  return null
}

function mergeStreamText(previous: string, incoming: string): string {
  if (!incoming || incoming === previous) return previous
  if (!previous) return incoming
  if (incoming.startsWith(previous) || previous.startsWith(incoming)) {
    return incoming.length >= previous.length ? incoming : previous
  }
  return previous + incoming
}

interface CandidateAccum {
  conversationId: string
  responseId: string
  candidateId: string
  text: string
  thought?: string
  media: Map<string, MuseMediaPartView>
  latestRaw: unknown[]
}

/**
 * Reassembles streamed `StreamGenerate` frames across candidates.
 * Gemini Web emits cumulative candidate snapshots (and occasionally delta chunks);
 * selecting the primary candidate yields a monotonic reply text.
 */
export class GeminiWebStreamAccumulator {
  private readonly candidates = new Map<string, CandidateAccum>()
  private primaryId: string | undefined
  private fallbackConversationId = ''
  private fallbackResponseId = ''
  private seq = 0

  push(payload: unknown): GeminiWebTurnSnapshot | null {
    let found = false
    const visit = (node: unknown, depth: number) => {
      if (depth > 8) return
      const candidate = extractCandidateFromNode(node)
      if (candidate) {
        found = true
        if (candidate.conversationId) this.fallbackConversationId = candidate.conversationId
        if (candidate.responseId) this.fallbackResponseId = candidate.responseId
        const key = candidate.candidateId || `anon_${this.primaryId ?? 0}`
        const existing = this.candidates.get(key)
        const text = mergeStreamText(existing?.text ?? '', candidate.text)
        const media = existing?.media ?? new Map<string, MuseMediaPartView>()
        collectMediaFromTree(candidate.raw, media)
        const thought = collectThoughtFromCandidate(candidate.raw) ?? existing?.thought
        this.candidates.set(key, {
          conversationId: candidate.conversationId || existing?.conversationId || this.fallbackConversationId,
          responseId: candidate.responseId || existing?.responseId || this.fallbackResponseId,
          candidateId: key,
          text,
          thought,
          media,
          latestRaw: candidate.raw
        })
        if (!this.primaryId) this.primaryId = key
        return
      }
      const arr = asArr(node)
      if (!arr) return
      // Conversation-level frame wrapper can carry conversation/response IDs at the front.
      if (typeof arr[0] === 'string' && arr[0].startsWith('c_')) this.fallbackConversationId = arr[0]
      if (typeof arr[1] === 'string' && arr[1].startsWith('r_')) this.fallbackResponseId = arr[1]
      for (const child of arr) visit(child, depth + 1)
    }
    visit(payload, 0)
    if (!found && this.candidates.size === 0) return null
    this.seq++
    return this.snapshot(false)
  }

  snapshot(done: boolean): GeminiWebTurnSnapshot | null {
    const primary = (this.primaryId ? this.candidates.get(this.primaryId) : undefined) ?? this.candidates.values().next().value
    if (!primary && !this.fallbackConversationId) return null
    const candidateId = primary?.candidateId || 'rc_pending'
    const conversationId = primary?.conversationId || this.fallbackConversationId
    const responseId = primary?.responseId || this.fallbackResponseId
    const raw = primary?.latestRaw ?? []
    const tools = primary ? collectToolsFromCandidate(raw, conversationId, candidateId, done) : []
    return {
      conversationId,
      responseId,
      candidateId,
      text: primary?.text ?? '',
      thought: primary?.thought,
      tools,
      media: primary ? [...primary.media.values()] : [],
      richWidgets: []
    }
  }

  get frameCount(): number {
    return this.seq
  }
}

// --- Conversation list & transcript normalization ---

function isConversationId(value: unknown): value is string {
  return typeof value === 'string' && /^(?:c_[\w-]+|[\w-]{16,})$/.test(value) && !value.startsWith('r_') && !value.startsWith('rc_')
}

function parseConversationEntry(entry: unknown[]): GeminiWebConversationSummary | null {
  const idIdx = entry.findIndex((v, idx) => idx < 3 && isConversationId(v))
  if (idIdx < 0) return null
  const conversationId = entry[idIdx] as string
  const title = entry.slice(0, 4).find((v, idx): v is string =>
    idx !== idIdx && typeof v === 'string' && v.trim().length > 0 &&
    !v.startsWith('c_') && !v.startsWith('r_') && !v.startsWith('rc_') && !/^gem_[\w-]+$/.test(v)
  )?.trim()
  const timestamps = entry.map(parseTimestampMs).filter((n) => n > 0)
  const updatedAtMs = timestamps.length > 0 ? Math.max(...timestamps) : 0
  const createdAtMs = timestamps.length > 1 ? Math.min(...timestamps) : undefined
  const gemId = entry.find((v): v is string => typeof v === 'string' && /^gem_[\w-]+$/.test(v))
  return {
    conversationId,
    title: title || 'Untitled conversation',
    updatedAtMs,
    createdAtMs,
    gemId
  }
}

export function parseGeminiWebConversations(raw: unknown): {
  conversations: GeminiWebConversationSummary[]
  nextPageToken?: string
} {
  const byId = new Map<string, GeminiWebConversationSummary>()
  let nextPageToken: string | undefined
  let nodesVisited = 0

  const visit = (node: unknown, depth: number) => {
    if (depth > 10 || ++nodesVisited > 20_000) return
    const arr = asArr(node)
    if (!arr) return
    const entry = parseConversationEntry(arr)
    if (entry) {
      const prev = byId.get(entry.conversationId)
      if (!prev || (prev.title === 'Untitled conversation' && entry.title !== 'Untitled conversation')) {
        byId.set(entry.conversationId, entry)
      }
      return
    }
    // Next page token in MaZiqc: [[...items], "token"]
    if (Array.isArray(arr[0]) && typeof arr[1] === 'string' && arr[1].length > 4 && !isConversationId(arr[1])) {
      nextPageToken = arr[1]
    }
    for (const child of arr) visit(child, depth + 1)
  }
  visit(raw, 0)

  const conversations = [...byId.values()].sort((a, b) => b.updatedAtMs - a.updatedAtMs)
  return { conversations, nextPageToken }
}

function isTextPartsArray(value: unknown): value is unknown[] {
  if (!Array.isArray(value) || typeof value[0] !== 'string') return false
  const first = value[0]
  if (first.startsWith('r_') || first.startsWith('rc_') || first.startsWith('c_')) return false
  return !isTurnMetaTuple(value)
}

function extractUserPromptNode(node: unknown): {
  id: string
  text: string
  createdAt: number
  raw: unknown[]
} | null {
  const arr = asArr(node)
  if (!arr || arr.length < 1) return null
  if (isTurnMetaTuple(arr[0]) || (typeof arr[0] === 'string' && arr[0].startsWith('rc_'))) return null
  // User turn in AF_initDataCallback: ["r_<reqId>", ["<prompt>", ...attachments], ..., [sec, nanos]]
  // or [["<prompt>", ...], ..., "r_<reqId>", ...]
  const reqIdx = arr.findIndex((v, i) => i < 4 && typeof v === 'string' && v.startsWith('r_') && !v.startsWith('rc_'))
  // An explicit response ID fixes the prompt position, even when the text itself looks like an ID.
  const partsIdx = reqIdx === 0 && Array.isArray(arr[1]) && typeof arr[1][0] === 'string'
    ? 1 : arr.findIndex((v, i) => i < 2 && isTextPartsArray(v))
  if (partsIdx < 0) return null
  const parts = arr[partsIdx] as unknown[]
  const text = typeof parts[0] === 'string' ? parts[0] : ''
  if (!text.trim()) return null
  const id = reqIdx >= 0 ? (arr[reqIdx] as string) : ''
  const createdAt = arr.map(parseTimestampMs).find((n) => n > 0) ?? 0
  if (!id && createdAt === 0) return null
  return { id, text, createdAt, raw: arr }
}

export function parseGeminiWebConversation(raw: unknown, conversationId: string): GeminiWebConversationTranscript {
  const messages: GeminiWebTranscriptMessage[] = []
  let lastTurn: GeminiWebTurnCursor | undefined
  let pendingUser: { id: string; text: string; createdAt: number; media: MuseMediaPartView[] } | null = null
  let pendingAssistant: {
    responseId: string
    candidateId: string
    text: string
    createdAt: number
    thought?: string
    media: Map<string, MuseMediaPartView>
    latestRaw: unknown[]
  } | null = null
  let turnSeq = 0
  let nodesVisited = 0
  let currentUserId = ''
  let currentUserCreatedAt = 0

  const flushAssistant = () => {
    if (!pendingAssistant) return
    const candId = pendingAssistant.candidateId || `turn_${turnSeq}`
    const text = pendingAssistant.text.trim()
    const tools = collectToolsFromCandidate(pendingAssistant.latestRaw, conversationId, candId, true)
    if (text || tools.length > 0 || pendingAssistant.media.size > 0) {
      messages.push({
        id: pendingAssistant.candidateId || `geminiweb_${conversationId}_a_${turnSeq}`,
        role: 'assistant',
        text,
        createdAt: pendingAssistant.createdAt || (currentUserCreatedAt ? currentUserCreatedAt + 1000 : Date.now()),
        thought: pendingAssistant.thought,
        tools: tools.length > 0 ? tools : undefined,
        media: pendingAssistant.media.size > 0 ? [...pendingAssistant.media.values()] : undefined
      })
    }
    lastTurn = {
      conversationId,
      responseId: pendingAssistant.responseId || currentUserId,
      candidateId: pendingAssistant.candidateId
    }
    pendingAssistant = null
  }

  const flushUser = () => {
    if (!pendingUser) return
    turnSeq++
    currentUserId = pendingUser.id
    currentUserCreatedAt = pendingUser.createdAt
    // A completed reply replaces this cursor. A pending turn must not inherit an older draft.
    lastTurn = { conversationId, responseId: currentUserId, candidateId: '' }
    messages.push({
      id: pendingUser.id || `geminiweb_${conversationId}_u_${turnSeq}`,
      role: 'user',
      text: pendingUser.text.trim(),
      createdAt: pendingUser.createdAt || Date.now(),
      media: pendingUser.media.length > 0 ? pendingUser.media : undefined
    })
    pendingUser = null
  }

  const visit = (node: unknown, depth: number, turnTime?: number) => {
    if (depth > 14 || ++nodesVisited > 30_000) return
    const arr = asArr(node)
    if (!arr) return

    const user = extractUserPromptNode(arr)
    if (user) {
      flushAssistant()
      flushUser()
      const mediaMap = new Map<string, MuseMediaPartView>()
      collectMediaFromTree(user.raw, mediaMap)
      pendingUser = { id: user.id, text: user.text, createdAt: turnTime ?? user.createdAt, media: [...mediaMap.values()] }
      return
    }

    const candidate = extractCandidateFromNode(arr)
    if (candidate) {
      const key = candidate.candidateId || `turn_${turnSeq}`
      const sameTurn = pendingAssistant && pendingAssistant.candidateId === key
      if (!pendingAssistant || (!sameTurn && pendingAssistant.candidateId && candidate.candidateId !== pendingAssistant.candidateId)) {
        // First candidate of a turn wins; alternate drafts for the same user prompt are ignored once one is collected.
        if (!pendingAssistant) {
          flushUser()
          const media = new Map<string, MuseMediaPartView>()
          collectMediaFromTree(candidate.raw, media)
          pendingAssistant = {
            responseId: candidate.responseId,
            candidateId: candidate.candidateId,
            text: candidate.text,
            createdAt: turnTime ?? candidate.createdAt,
            thought: collectThoughtFromCandidate(candidate.raw),
            media,
            latestRaw: candidate.raw
          }
        }
      } else {
        pendingAssistant.text = mergeStreamText(pendingAssistant.text, candidate.text)
        collectMediaFromTree(candidate.raw, pendingAssistant.media)
        pendingAssistant.thought = collectThoughtFromCandidate(candidate.raw) ?? pendingAssistant.thought
        pendingAssistant.latestRaw = candidate.raw
      }
      return
    }

    for (const child of arr) visit(child, depth + 1, turnTime)
  }

  // hNvQHb returns newest-first turns with the prompt and candidate list in separate slots.
  const turns = asArr(asArr(raw)?.[0])
  if (turns?.length && turns.every((turn): turn is unknown[] =>
    Array.isArray(turn)
    && Array.isArray(turn[GET_CONVERSATION_TURN_SLOTS.IDS])
    && asStr(turn[GET_CONVERSATION_TURN_SLOTS.IDS][1])?.startsWith('r_') === true
    && (
      Array.isArray(turn[GET_CONVERSATION_TURN_SLOTS.USER_PROMPT])
      || Array.isArray(turn[GET_CONVERSATION_TURN_SLOTS.CANDIDATES])
    )
  )) {
    for (const row of turns.slice().reverse()) {
      const responseId = asArr(row[GET_CONVERSATION_TURN_SLOTS.IDS])?.[1]
      const prompt = asArr(row[GET_CONVERSATION_TURN_SLOTS.USER_PROMPT])?.[0]
      // The turn owns the timestamp. Small integers in candidate fields are status flags.
      const turnTime = parseTimestampMs(row[GET_CONVERSATION_TURN_SLOTS.TIMESTAMP]) || Date.now()
      if (Array.isArray(prompt) && typeof prompt[0] === 'string') visit([responseId, prompt], 0, turnTime)
      visit(asArr(row[GET_CONVERSATION_TURN_SLOTS.CANDIDATES])?.[0], 0, turnTime)
    }
  } else {
    const sources = Array.isArray(raw) && raw.every((item) => item && typeof item === 'object' && !Array.isArray(item) && 'data' in item)
      ? (raw as Array<{ data: unknown }>).map((d) => d.data)
      : [raw]
    for (const source of sources) visit(source, 0)
  }
  flushAssistant()
  flushUser()

  const title = messages.find((m) => m.role === 'user')?.text.split('\n')[0]?.slice(0, 80)
  return { conversationId, title, messages, lastTurn }
}
