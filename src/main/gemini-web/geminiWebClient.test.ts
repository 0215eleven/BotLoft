import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  GEMINI_WEB_AUTH_USER_HOST,
  cancelGeminiWebRun,
  clearGeminiWebAccountState,
  deleteGeminiWebConversation,
  fetchGeminiWebConversation,
  fetchGeminiWebConversations,
  fetchGeminiWebMedia,
  getGeminiWebAuthUser,
  matchGeminiWebRecoveredTurn,
  normalizeGeminiWebPromptForMatch,
  probeGeminiWebSession,
  renameGeminiWebConversation,
  sendAndStreamGeminiWebMessage
} from './geminiWebClient'
import { GEMINI_WEB_ORIGIN, type GeminiWebTurnEvent } from './geminiWebProtocol'

const { fetchRpc, getUserAgent, getCookies, savedAuthUsers } = vi.hoisted(() => ({
  fetchRpc: vi.fn<(url: string, opts: RequestInit) => Promise<Response>>(),
  getUserAgent: vi.fn(() => 'Mozilla/5.0 Chrome/140.0.0.0 Electron/45.0.0 BotLoft/0.21.0'),
  getCookies: vi.fn(async (_filter: { url: string }) => [
    { name: 'SAPISID', value: 'fixture-sapisid' },
    { name: '__Secure-1PSID', value: 'fixture-1psid' }
  ]),
  savedAuthUsers: new Map<string, { name: string; value: string }>()
}))

vi.mock('electron', () => ({
  session: {
    fromPartition: (partition: string) => ({
      fetch: fetchRpc,
      getUserAgent,
      cookies: {
        get: async (filter: { url: string }) => {
          if (new URL(filter.url).hostname !== GEMINI_WEB_AUTH_USER_HOST) return getCookies(filter)
          const saved = savedAuthUsers.get(partition)
          return saved ? [saved] : []
        },
        set: async (details: { name: string; value: string }) => {
          savedAuthUsers.set(partition, { name: details.name, value: details.value })
        }
      }
    })
  }
}))
vi.mock('../muse/accountProxy', () => ({ applyProxyToPartition: async () => undefined }))
vi.mock('../webContentsViewManager', () => ({ partitionForAccount: (id: string) => id }))

const APP_HTML = `<!doctype html><html><body>
  <script>window.WIZ_global_data = {"SNlM0e":"at-fixture-token","cfb2h":"bl-fixture","FdrFJe":"-99","opf0pb":"person@example.com"};</script>
  <div>Google AI Ultra</div>
  <script>AF_initDataCallback({key: 'ds:0', data:[[["c_bootstrap1234567", "From bootstrap", [1700000000, 0]]]]});</script>
</body></html>`

function encodeChunk(rows: unknown[]): string {
  const json = JSON.stringify(rows)
  return `${json.length}\n${json}\n`
}

function wrb(rpcId: string | null, payload: unknown): string {
  return encodeChunk([['wrb.fr', rpcId, JSON.stringify(payload), null, null, null, 'generic']])
}

function withUrl(res: Response, url: string): Response {
  Object.defineProperty(res, 'url', { value: url })
  return res
}

function htmlResponse(html: string, url?: string): Response {
  const res = new Response(html, { status: 200, headers: { 'content-type': 'text/html' } })
  return url ? withUrl(res, url) : res
}

function streamResponse(chunks: string[], hooks?: { onCancel?: () => void; onRelease?: () => void; failAfterFirst?: boolean }): Response {
  const queue = [...chunks]
  let sentFirst = false
  return {
    ok: true,
    status: 200,
    headers: new Headers(),
    body: {
      getReader: () => ({
        read: async () => {
          if (hooks?.failAfterFirst && sentFirst) throw new Error('socket reset mid-stream')
          const next = queue.shift()
          if (next !== undefined) sentFirst = true
          return { done: next === undefined, value: next !== undefined ? new TextEncoder().encode(next) : undefined }
        },
        cancel: async () => { hooks?.onCancel?.() },
        releaseLock: () => { hooks?.onRelease?.() }
      })
    }
  } as unknown as Response
}

describe('Gemini Web session probing', () => {
  beforeEach(() => {
    fetchRpc.mockReset()
    getCookies.mockReset()
    getCookies.mockResolvedValue([
      { name: 'SAPISID', value: 'fixture-sapisid' },
      { name: '__Secure-1PSID', value: 'fixture-1psid' }
    ])
    savedAuthUsers.clear()
    clearGeminiWebAccountState('acct')
  })

  it('returns no-cookies without making network calls when signing cookies are absent', async () => {
    getCookies.mockResolvedValue([{ name: 'NID', value: 'anon' }])
    const probe = await probeGeminiWebSession('acct')
    expect(probe).toMatchObject({ signedIn: false, reason: 'no-cookies' })
    expect(fetchRpc).not.toHaveBeenCalled()
  })

  it('verifies /app bootstrap with SAPISIDHASH and a clean Chrome User-Agent', async () => {
    fetchRpc.mockResolvedValueOnce(withUrl(htmlResponse(APP_HTML), `${GEMINI_WEB_ORIGIN}/app`))
    const probe = await probeGeminiWebSession('acct')
    expect(probe).toMatchObject({
      signedIn: true,
      profile: { email: 'person@example.com', planDisplayName: 'Google AI Ultra' }
    })
    const [url, req] = fetchRpc.mock.lastCall!
    expect(url).toBe(`${GEMINI_WEB_ORIGIN}/app`)
    const headers = new Headers(req.headers)
    expect(headers.get('Authorization')).toMatch(/^SAPISIDHASH /)
    expect(headers.get('User-Agent')).toContain('Chrome/')
    expect(headers.get('User-Agent')).not.toContain('Electron')
    expect(headers.get('User-Agent')).not.toContain('BotLoft')
    expect(req.credentials).toBe('include')
  })

  it('accepts a signed-in app page with a fallback login URL in a script', async () => {
    const html = APP_HTML.replace('</body>', `<script nonce="fixture">
      window.loginUrl = "https://accounts.google.com/ServiceLogin?continue=...";
    </script></body>`)
    fetchRpc.mockImplementation(async () => htmlResponse(html, `${GEMINI_WEB_ORIGIN}/app`))
    await expect(probeGeminiWebSession('acct')).resolves.toMatchObject({
      signedIn: true,
      profile: { email: 'person@example.com' }
    })
    expect(fetchRpc).toHaveBeenCalledOnce()
  })

  it('still rejects a sign-in link outside scripts, even with bootstrap data', async () => {
    const html = APP_HTML.replace('</body>', '<a href="https://accounts.google.com/ServiceLogin">Sign in</a></body>')
    fetchRpc.mockImplementation(async () => htmlResponse(html, `${GEMINI_WEB_ORIGIN}/app`))
    await expect(probeGeminiWebSession('acct')).resolves.toMatchObject({ signedIn: false, reason: 'unauthorized' })
    expect(savedAuthUsers.size).toBe(0)
  })

  it('falls back across multi-account authuser indices on 401 and persists the verified index', async () => {
    fetchRpc.mockImplementation(async (_url, req) => {
      const authUser = new Headers(req.headers).get('X-Goog-AuthUser')
      if (authUser !== '2') return new Response('Unauthorized', { status: 401 })
      return withUrl(htmlResponse(APP_HTML), `${GEMINI_WEB_ORIGIN}/u/2/app?authuser=2`)
    })
    await expect(probeGeminiWebSession('acct', '0')).resolves.toMatchObject({ signedIn: true })
    expect(fetchRpc.mock.calls.map(([, req]) => new Headers(req.headers).get('X-Goog-AuthUser'))).toEqual(['0', '1', '2'])
    await expect(getGeminiWebAuthUser('acct')).resolves.toBe('2')
  })

  it('detects redirects to Google ServiceLogin as an expired / signed-out session', async () => {
    fetchRpc.mockImplementation(async () =>
      withUrl(new Response('<html>Sign in</html>'), 'https://accounts.google.com/ServiceLogin?continue=https://gemini.google.com/app')
    )
    await expect(probeGeminiWebSession('acct')).resolves.toMatchObject({ signedIn: false, reason: 'unauthorized' })
  })

  it('explains when document.cookie was pasted without HttpOnly SID cookies', async () => {
    getCookies.mockResolvedValue([{ name: 'SAPISID', value: 'only-sapisid' }])
    fetchRpc.mockImplementation(async () => new Response('Unauthorized', { status: 401 }))
    const probe = await probeGeminiWebSession('acct')
    expect(probe.signedIn).toBe(false)
    if (!probe.signedIn) expect(probe.message).toContain('SID')
  })

  it('classifies HTTP 429 as rate-limited without exhausting authuser candidates', async () => {
    fetchRpc.mockResolvedValueOnce(new Response('Slow down', { status: 429 }))
    await expect(probeGeminiWebSession('acct')).resolves.toMatchObject({ signedIn: false, reason: 'rate-limited' })
    expect(fetchRpc).toHaveBeenCalledOnce()
  })
})

describe('Gemini Web conversation RPCs', () => {
  beforeEach(() => {
    fetchRpc.mockReset()
    savedAuthUsers.clear()
    clearGeminiWebAccountState('acct')
  })

  it('lists conversations via batchexecute MaZiqc and falls back to bootstrap conversations', async () => {
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(
      `)]}'\n\n${wrb('MaZiqc', [[['c_rpc12345678901', 'RPC chat', [1700000500, 0]]], 'tok'])}`,
      { status: 200 }
    ))
    const list = await fetchGeminiWebConversations('acct')
    expect(list.map((c) => c.conversationId)).toEqual(['c_rpc12345678901'])
    const [, rpcReq] = fetchRpc.mock.lastCall!
    const body = new URLSearchParams(String(rpcReq.body))
    expect(body.get('at')).toBe('at-fixture-token')
    expect(JSON.parse(body.get('f.req')!)[0][0][0]).toBe('MaZiqc')

    clearGeminiWebAccountState('acct')
    fetchRpc.mockReset()
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response('Not found', { status: 404 }))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    const fallback = await fetchGeminiWebConversations('acct')
    expect(fallback.map((c) => c.conversationId)).toEqual(['c_bootstrap1234567'])
  })

  it('uses hNvQHb only to read turns, restoring their order and the latest cursor', async () => {
    const turn = (i: number) => [
      ['c_abc', `r_${i}`], null, [[`question ${i}`]], [[[`rc_${i}`, [`answer ${i}`]]]]
    ]
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(")]}'\n" + wrb('hNvQHb', [[turn(2), turn(1)]])))
    const result = await fetchGeminiWebConversation('acct', 'c_abc')
    const [endpoint, request] = fetchRpc.mock.lastCall!
    expect(new URL(endpoint).searchParams.get('rpcids')).toBe('hNvQHb')
    const calls = JSON.parse(new URLSearchParams(String(request.body)).get('f.req')!)
    expect(JSON.parse(calls[0][0][1])).toEqual(['c_abc', 30, null, 1, [1], [4], null, 1])
    expect(result.messages.map(m => m.text)).toEqual(['question 1', 'answer 1', 'question 2', 'answer 2'])
    expect(result.lastTurn).toEqual({ conversationId: 'c_abc', responseId: 'r_2', candidateId: 'rc_2' })
  })

  it.each([429, 503])('does not turn a history HTTP %i failure into an empty conversation', async (status) => {
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(null, { status }))
    await expect(fetchGeminiWebConversation('acct', 'c_abc')).rejects.toMatchObject({ status })
  })

  it('keeps a genuinely empty conversation distinct from a missing history response', async () => {
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(wrb('hNvQHb', [[]])))
    await expect(fetchGeminiWebConversation('acct', 'c_abc')).resolves.toMatchObject({ messages: [] })
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(''))
    await expect(fetchGeminiWebConversation('acct', 'c_abc')).rejects.toMatchObject({ status: 502 })
  })

  it('loads, renames, and deletes cloud conversations', async () => {
    const convHtml = `<!doctype html><html><script>WIZ_global_data = {"SNlM0e":"tok"};</script>
      <script>AF_initDataCallback({key: 'ds:1', data:[null, [[["r_u1", ["Hi"], null, [1700000000, 0]], [["rc_a1", ["Hello!"], null, [1700000001, 0]]]]]]});</script></html>`
    fetchRpc.mockResolvedValueOnce(htmlResponse(convHtml, `${GEMINI_WEB_ORIGIN}/app/c_conv1234567890`))
    const transcript = await fetchGeminiWebConversation('acct', 'conv1234567890')
    expect(transcript.messages.map((m) => [m.role, m.text])).toEqual([['user', 'Hi'], ['assistant', 'Hello!']])
    expect(transcript.lastTurn).toEqual({ conversationId: 'c_conv1234567890', responseId: 'r_u1', candidateId: 'rc_a1' })

    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(`)]}'\n${wrb('z6a0Od', [])}`))
    await renameGeminiWebConversation('acct', 'c_conv1234567890', 'Renamed')

    fetchRpc.mockResolvedValueOnce(new Response(`)]}'\n${wrb('ST9vvd', [])}`))
    await deleteGeminiWebConversation('acct', 'c_conv1234567890')
    const rpcIds = fetchRpc.mock.calls
      .filter(([, req]) => req.method === 'POST')
      .map(([, req]) => JSON.parse(new URLSearchParams(String(req.body)).get('f.req')!)[0][0][0])
    expect(rpcIds).toEqual(['z6a0Od', 'ST9vvd'])
  })
})

describe('Gemini Web StreamGenerate turns', () => {
  beforeEach(() => {
    fetchRpc.mockReset()
    savedAuthUsers.clear()
    clearGeminiWebAccountState('acct')
  })
  afterEach(() => {
    cancelGeminiWebRun('acct')
  })

  it('streams accepted -> deltas -> final reply, then threads follow-ups onto the cached cursor', async () => {
    const cancelReader = vi.fn()
    const releaseReader = vi.fn()
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + wrb(null, [null, ['c_new1234567890', 'r_1'], null, null, [['rc_1', ['Hello']]]]),
      wrb(null, [null, null, null, null, [['rc_1', ['Hello **world**']]]])
    ], { onCancel: cancelReader, onRelease: releaseReader }))

    const events: GeminiWebTurnEvent[] = []
    const ack = await sendAndStreamGeminiWebMessage({
      accountId: 'acct',
      conversationId: 'bot-1',
      clientMessageId: 'msg-1',
      text: 'Hi',
      onEvent: (e) => events.push(e)
    })
    expect(ack).toEqual({ sessionId: '', messageId: 'msg-1' })
    const [url, req] = fetchRpc.mock.lastCall!
    const target = new URL(url)
    expect(target.origin).toBe(GEMINI_WEB_ORIGIN)
    expect(target.pathname).toBe('/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate')
    expect(target.searchParams.has('rpcids')).toBe(false)
    expect(target.searchParams.get('bl')).toBe('bl-fixture')
    expect(target.searchParams.get('f.sid')).toBe('-99')
    const form = new URLSearchParams(String(req.body))
    expect(form.get('at')).toBe('at-fixture-token')
    const [prefix, data] = JSON.parse(form.get('f.req')!)
    expect(prefix).toBeNull()
    expect(JSON.parse(data)[0][0]).toBe('Hi')
    expect(JSON.parse(data)[2].slice(0, 3)).toEqual(['', '', ''])
    await vi.waitFor(() => expect(events.some((e) => e.type === 'stream' && e.done)).toBe(true))

    const streams = events.filter((e) => e.type === 'stream')
    expect(events.some((e) => e.type === 'accepted' && e.sessionId === 'c_new1234567890')).toBe(true)
    expect(streams[0]).toMatchObject({ done: false, text: 'Hello', sessionId: 'c_new1234567890', replyId: 'geminiweb_rc_1' })
    expect(streams.at(-1)).toMatchObject({ done: true, text: 'Hello **world**', sessionId: 'c_new1234567890' })
    expect(cancelReader).toHaveBeenCalledOnce()
    expect(releaseReader).toHaveBeenCalledOnce()

    // Follow-up turn reuses bootstrap and sends the previous (c_, r_, rc_) cursor.
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + wrb(null, [[[['c_new1234567890', 'r_2', 'rc_2']], ['Follow-up answer']]])
    ]))
    const followEvents: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct',
      conversationId: 'bot-1',
      sessionId: 'c_new1234567890',
      clientMessageId: 'msg-2',
      text: 'Next',
      onEvent: (e) => followEvents.push(e)
    })
    await vi.waitFor(() => expect(followEvents.some((e) => e.type === 'stream' && e.done)).toBe(true))
    const [, followReq] = fetchRpc.mock.lastCall!
    const freq = JSON.parse(new URLSearchParams(String(followReq.body)).get('f.req')!)
    const inner = JSON.parse(freq[1])
    expect(inner[0][0]).toBe('Next')
    expect(inner[2].slice(0, 3)).toEqual(['c_new1234567890', 'r_1', 'rc_1'])
  })

  it('passes the latest unanswered response ID, without an older candidate, to the next request', async () => {
    const turns = [
      [['c_abc', 'r_2'], null, [['pending']], null],
      [['c_abc', 'r_1'], null, [['earlier']], [[['rc_1', ['done']]]]]
    ]
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(wrb('hNvQHb', [turns])))
    fetchRpc.mockResolvedValueOnce(new Response(null, { status: 429 }))
    await expect(sendAndStreamGeminiWebMessage({
      accountId: 'acct', conversationId: 'bot', sessionId: 'c_abc', text: 'next', onEvent: () => {}
    })).rejects.toMatchObject({ status: 429 })
    const body = new URLSearchParams(String(fetchRpc.mock.lastCall![1].body))
    const inner = JSON.parse(JSON.parse(body.get('f.req')!)[1])
    expect(inner[2].slice(0, 3)).toEqual(['c_abc', 'r_2', ''])
  })

  it('recovers a repeated question only after a fresh answer appears in history', async () => {
    const history = (fresh: boolean) => htmlResponse(`<script>WIZ_global_data = {"SNlM0e":"tok"};</script>
      <script>AF_initDataCallback({key:'ds:1',data:[null,[
        [["r_old",["again"]],[["rc_old",["old answer"]]]]
        ${fresh ? ',[["r_new",["again"]],[["rc_new",["new answer"]]]]' : ''}
      ]]});</script>`)
    fetchRpc.mockResolvedValueOnce(history(false))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([wrb(null, [])]))
    fetchRpc.mockResolvedValueOnce(history(false))
    fetchRpc.mockResolvedValueOnce(history(true))
    const events: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct', conversationId: 'bot', sessionId: 'c_abc', text: 'again', onEvent: e => events.push(e)
    })
    await vi.waitFor(() => expect(events.some(e => e.type === 'stream' && e.done)).toBe(true), { timeout: 5000 })
    expect(events.filter(e => e.type === 'stream' && e.done)).toMatchObject([{ text: 'new answer' }])
    expect(fetchRpc.mock.calls.filter(([url]) => url.includes('/StreamGenerate'))).toHaveLength(1)
  })

  it('rejects pre-acceptance HTTP errors without emitting accepted', async () => {
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response('Rate limited', { status: 429 }))
    const events: GeminiWebTurnEvent[] = []
    await expect(sendAndStreamGeminiWebMessage({
      accountId: 'acct',
      conversationId: 'bot-1',
      clientMessageId: 'msg-err',
      text: 'Hi',
      onEvent: (e) => events.push(e)
    })).rejects.toMatchObject({ status: 429 })
    expect(events.some((e) => e.type === 'accepted')).toBe(false)
  })

  it('recovers the assistant reply from conversation history when the stream drops after acceptance', async () => {
    const convHtml = `<!doctype html><html><script>WIZ_global_data = {"SNlM0e":"tok"};</script>
      <script>AF_initDataCallback({key: 'ds:1', data:[null, [[["r_u1", ["Recover me"], null, [1700000000, 0]], [["rc_recovered", ["Recovered reply"], null, [1700000001, 0]]]]]]});</script></html>`
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + wrb(null, [[[['c_rec1234567890', 'r_u1', 'rc_recovered']], ['Recov']]])
    ], { failAfterFirst: true }))
    fetchRpc.mockResolvedValueOnce(htmlResponse(convHtml, `${GEMINI_WEB_ORIGIN}/app/c_rec1234567890`))

    const events: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct',
      conversationId: 'bot-1',
      clientMessageId: 'msg-rec',
      text: 'Recover me',
      onEvent: (e) => events.push(e)
    })
    await vi.waitFor(() => expect(events.some((e) => e.type === 'stream' && e.done)).toBe(true))
    const last = events.filter((e) => e.type === 'stream').at(-1)
    expect(last).toMatchObject({ done: true, text: 'Recovered reply', sessionId: 'c_rec1234567890' })
    expect(last && 'error' in last ? last.error : undefined).toBeUndefined()
  })
})

describe('PR #146 review regressions (client & IPC)', () => {
  beforeEach(() => {
    fetchRpc.mockReset()
    savedAuthUsers.clear()
    clearGeminiWebAccountState('acct')
  })
  afterEach(() => {
    cancelGeminiWebRun('acct')
  })

  it('emits a terminal 502 error instead of hanging on a housekeeping-only new-chat stream', async () => {
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + encodeChunk([['di', 1], ['af.httprm', 1, 'ok']])
    ]))
    const events: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct', conversationId: 'bot-1', clientMessageId: 'msg-empty', text: 'Hi', onEvent: (e) => events.push(e)
    })
    await vi.waitFor(() => expect(events.some((e) => e.type === 'stream' && e.done)).toBe(true))
    expect(events.some((e) => e.type === 'accepted')).toBe(false)
    expect(events.filter((e) => e.type === 'stream').at(-1)).toMatchObject({
      done: true,
      error: { status: 502, message: expect.stringContaining('no StreamGenerate payload') }
    })
  })

  it.each(['New question', 'Earlier'])('never replays an old reply when the stream is empty for "%s"', async (question) => {
    const emptyConvHtml = `<!doctype html><html><script>WIZ_global_data = {"SNlM0e":"tok"};</script>
      <script>AF_initDataCallback({key: 'ds:1', data:[null, [[["r_u1", ["Earlier"], null, [1700000000, 0]], [["rc_a1", ["Earlier reply"], null, [1700000001, 0]]]]]]});</script></html>`
    fetchRpc.mockResolvedValueOnce(htmlResponse(emptyConvHtml, `${GEMINI_WEB_ORIGIN}/app/c_empty123456789`))
    await fetchGeminiWebConversation('acct', 'c_empty123456789')
    fetchRpc.mockClear()

    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + wrb(null, [])
    ]))
    for (let i = 0; i < 3; i++) {
      fetchRpc.mockResolvedValueOnce(htmlResponse(emptyConvHtml, `${GEMINI_WEB_ORIGIN}/app/c_empty123456789`))
    }
    const events: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct', conversationId: 'bot-1', sessionId: 'c_empty123456789',
      clientMessageId: 'msg-empty-existing', text: question, onEvent: (e) => events.push(e)
    })
    await vi.waitFor(() => expect(events.some((e) => e.type === 'stream' && e.done)).toBe(true), { timeout: 6000 })
    expect(events.filter((e) => e.type === 'stream').at(-1)).toMatchObject({
      done: true, error: { status: 502, message: expect.stringContaining('no StreamGenerate payload') }
    })
    // Exactly 3 recovery fetches (no duplicate loop in catch).
    expect(fetchRpc.mock.calls.filter(([u]) => u.includes('/app/c_empty123456789'))).toHaveLength(3)
  })

  it('surfaces first-frame null-payload 401 before acceptance with HTTP status and neutral activity text', async () => {
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + encodeChunk([['wrb.fr', null, null, null, null, 401]])
    ]))
    const events: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct', conversationId: 'bot-1', clientMessageId: 'msg-401', text: 'Hi', onEvent: (e) => events.push(e)
    })
    await vi.waitFor(() => expect(events.some((e) => e.type === 'stream' && e.done)).toBe(true))
    expect(events.some((e) => e.type === 'accepted')).toBe(false)
    expect(events.find((e) => e.type === 'activity' && e.busy)).toMatchObject({ activityText: null })
    expect(events.filter((e) => e.type === 'stream').at(-1)).toMatchObject({
      done: true, error: { status: 401, message: expect.stringContaining('RPC 401') }
    })
  })

  it('normalizes bare conversation IDs in rename and delete and clears the normalized cursor', async () => {
    const convHtml = `<!doctype html><html><script>WIZ_global_data = {"SNlM0e":"tok"};</script>
      <script>AF_initDataCallback({key: 'ds:1', data:[null, [[["r_u1", ["Hi"], null, [1700000000, 0]], [["rc_a1", ["Hello!"], null, [1700000001, 0]]]]]]});</script></html>`
    fetchRpc.mockResolvedValueOnce(htmlResponse(convHtml))
    await fetchGeminiWebConversation('acct', 'bare1234567890')

    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(new Response(`)]}'\n${wrb('z6a0Od', [])}`))
    await renameGeminiWebConversation('acct', 'bare1234567890', 'Renamed')
    fetchRpc.mockResolvedValueOnce(new Response(`)]}'\n${wrb('ST9vvd', [])}`))
    await deleteGeminiWebConversation('acct', 'bare1234567890')

    const payloads = fetchRpc.mock.calls
      .filter(([, req]) => req.method === 'POST')
      .map(([, req]) => {
        const outer = JSON.parse(new URLSearchParams(String(req.body)).get('f.req')!)
        return [outer[0][0][0], JSON.parse(outer[0][0][1])]
      })
    expect(payloads).toEqual([
      ['z6a0Od', ['c_bare1234567890', 'Renamed']],
      ['ST9vvd', ['c_bare1234567890']]
    ])

    // Cursor was cleared: next send must re-read /app/c_bare1234567890 before posting.
    fetchRpc.mockResolvedValueOnce(htmlResponse(convHtml, `${GEMINI_WEB_ORIGIN}/app/c_bare1234567890`))
    fetchRpc.mockResolvedValueOnce(htmlResponse(APP_HTML))
    fetchRpc.mockResolvedValueOnce(streamResponse([
      ")]}'\n\n" + wrb(null, [[[['c_bare1234567890', 'r_2', 'rc_2']], ['Next']]])
    ]))
    const events: GeminiWebTurnEvent[] = []
    await sendAndStreamGeminiWebMessage({
      accountId: 'acct', conversationId: 'bot-1', sessionId: 'bare1234567890', text: 'Again', onEvent: (e) => events.push(e)
    })
    await vi.waitFor(() => expect(events.some((e) => e.type === 'stream' && e.done)).toBe(true))
    expect(fetchRpc.mock.calls.some(([u]) => u.includes('/app/c_bare1234567890'))).toBe(true)
  })

  it('fetches allowlisted Google media through the partition and follows same-allowlist redirects', async () => {
    const pngBytes = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3])
    fetchRpc
      .mockResolvedValueOnce(new Response(null, {
        status: 302,
        headers: { location: 'https://storage.googleapis.com/gemini-bucket/out.bin' }
      }))
      .mockResolvedValueOnce(new Response(pngBytes, {
        status: 200,
        headers: { 'content-type': 'application/octet-stream' }
      }))

    const media = await fetchGeminiWebMedia('acct', 'https://lh3.googleusercontent.com/img-1')
    expect(fetchRpc).toHaveBeenCalledTimes(2)
    expect(fetchRpc.mock.calls[0]?.[1]).toMatchObject({ credentials: 'include', redirect: 'manual' })
    expect(fetchRpc.mock.calls[1]?.[0]).toBe('https://storage.googleapis.com/gemini-bucket/out.bin')
    expect(media).toEqual({
      dataBase64: Buffer.from(pngBytes).toString('base64'),
      mimeType: 'image/png',
      filename: 'out.bin'
    })
  })

  it('rejects disallowed media hosts, credential-bearing URLs, and cross-host redirects without fetching them', async () => {
    const { fetchGeminiWebMedia: fetchMedia } = await import('./geminiWebClient')
    await expect(fetchMedia('acct', 'https://evil.com/a.png')).rejects.toMatchObject({ status: 400 })
    await expect(fetchMedia('acct', 'http://lh3.googleusercontent.com/a.png')).rejects.toMatchObject({ status: 400 })
    await expect(fetchMedia('acct', 'https://googleusercontent.com.evil.com/a.png')).rejects.toMatchObject({ status: 400 })
    expect(fetchRpc).not.toHaveBeenCalled()

    fetchRpc.mockResolvedValueOnce(new Response(null, {
      status: 302,
      headers: { location: 'https://evil.com/steal' }
    }))
    await expect(fetchMedia('acct', 'https://lh3.googleusercontent.com/redirect-out')).rejects.toMatchObject({
      status: 400,
      message: expect.stringContaining('disallowed host')
    })
    expect(fetchRpc).toHaveBeenCalledTimes(1)
  })

  it('caps media downloads by Content-Length and by streamed bytes', async () => {
    const { fetchGeminiWebMedia: fetchMedia } = await import('./geminiWebClient')
    const cancelBody = vi.fn(async () => undefined)
    fetchRpc.mockResolvedValueOnce({
      ok: true, status: 200,
      headers: new Headers({ 'content-length': '999' }),
      body: { cancel: cancelBody }
    } as unknown as Response)
    await expect(fetchMedia('acct', 'https://lh3.googleusercontent.com/huge', undefined, 100)).rejects.toMatchObject({ status: 413 })
    expect(cancelBody).toHaveBeenCalled()

    const chunks = [new Uint8Array(60), new Uint8Array(60)]
    fetchRpc.mockResolvedValueOnce(streamResponseRaw(chunks))
    await expect(fetchMedia('acct', 'https://lh3.googleusercontent.com/chunked', undefined, 100)).rejects.toMatchObject({ status: 413 })
  })
})

describe('matchGeminiWebRecoveredTurn edge cases & diagnostics', () => {
  it('normalizes CRLF and repeated whitespace when matching prompt text', () => {
    expect(normalizeGeminiWebPromptForMatch('  Hello\r\n\tworld  \r\n next ')).toBe('Hello world next')

    const match = matchGeminiWebRecoveredTurn(
      {
        conversationId: 'c_ws',
        messages: [
          { id: 'r_1', role: 'user', text: 'Earlier', createdAt: 1 },
          { id: 'rc_1', role: 'assistant', text: 'Old answer', createdAt: 2 },
          { id: 'r_2', role: 'user', text: 'Line 1\nLine 2', createdAt: 3 },
          { id: 'rc_2', role: 'assistant', text: 'Normalized match', createdAt: 4 }
        ]
      },
      'Line 1\r\n  Line 2  ',
      { conversationId: 'c_ws', responseId: 'r_1', candidateId: 'rc_1' },
      null
    )
    expect(match).toMatchObject({ matched: true, matchMode: 'prompt_text', reply: { id: 'rc_2', text: 'Normalized match' } })
  })

  it('recovers attachment-annotated prompt turns when streamed responseId confirms turn identity', () => {
    const match = matchGeminiWebRecoveredTurn(
      {
        conversationId: 'c_att',
        messages: [
          { id: 'r_1', role: 'user', text: 'Old', createdAt: 1 },
          { id: 'rc_1', role: 'assistant', text: 'Old reply', createdAt: 2 },
          {
            id: 'r_2',
            role: 'user',
            text: '[Attachment: report.pdf] Summarize',
            createdAt: 3,
            media: [{ path: 'https://lh3.googleusercontent.com/a', mimeType: 'application/pdf', kind: 'file' }]
          },
          {
            id: 'rc_2',
            role: 'assistant',
            text: '',
            createdAt: 4,
            tools: [{ id: 'tool-1', name: 'google_search', status: 'completed' }]
          }
        ]
      },
      'Summarize',
      { conversationId: 'c_att', responseId: 'r_1', candidateId: 'rc_1' },
      { conversationId: 'c_att', responseId: 'r_2', candidateId: 'rc_pending' }
    )
    expect(match).toMatchObject({ matched: true, matchMode: 'streamed_turn_id', reply: { id: 'rc_2' } })
  })

  it('reports specific miss reasons without replaying previous turns', () => {
    const baseTranscript = {
      conversationId: 'c_diag',
      messages: [
        { id: 'r_1', role: 'user' as const, text: 'Earlier', createdAt: 1 },
        { id: 'rc_1', role: 'assistant' as const, text: 'Old reply', createdAt: 2 }
      ]
    }
    expect(matchGeminiWebRecoveredTurn(
      baseTranscript,
      'Earlier',
      { conversationId: 'c_diag', responseId: 'r_1', candidateId: 'rc_1' },
      null
    )).toEqual({ matched: false, reason: 'matches_previous_turn' })

    expect(matchGeminiWebRecoveredTurn(
      baseTranscript,
      'Different prompt',
      undefined,
      null
    )).toEqual({ matched: false, reason: 'prompt_mismatch' })

    expect(matchGeminiWebRecoveredTurn(
      {
        conversationId: 'c_diag',
        messages: [
          { id: 'r_2', role: 'user', text: 'Same', createdAt: 3 },
          { id: 'rc_2', role: 'assistant', text: 'Reply', createdAt: 4 }
        ]
      },
      'Same',
      { conversationId: 'c_diag', responseId: 'r_1', candidateId: 'rc_1' },
      null
    )).toEqual({ matched: false, reason: 'missing_previous_anchor' })
  })
})

function streamResponseRaw(chunks: Uint8Array[]): Response {
  const queue = [...chunks]
  return {
    ok: true,
    status: 200,
    headers: new Headers(),
    body: {
      getReader: () => ({
        read: async () => {
          const next = queue.shift()
          return { done: !next, value: next }
        },
        cancel: async () => undefined,
        releaseLock: () => undefined
      })
    }
  } as unknown as Response
}
