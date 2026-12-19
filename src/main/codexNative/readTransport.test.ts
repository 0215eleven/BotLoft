import { EventEmitter } from 'node:events'
import { PassThrough } from 'node:stream'
import { describe, expect, it, vi } from 'vitest'
import { openCodexReadTransport } from './readTransport'

function fakeServer(onMessage?: (value: Record<string, unknown>, output: PassThrough) => void) {
  const child = Object.assign(new EventEmitter(), {
    stdin: new PassThrough(), stdout: new PassThrough(), kill: vi.fn()
  })
  const sent: Record<string, unknown>[] = []
  child.stdin.setEncoding('utf8')
  child.stdin.on('data', (line: string) => {
    const value = JSON.parse(line) as Record<string, unknown>
    sent.push(value)
    onMessage?.(value, child.stdout)
  })
  return { child, sent }
}

function answer(value: Record<string, unknown>, output: PassThrough) {
  if (typeof value.id !== 'number') return
  const result = value.method === 'initialize' ? { userAgent: 'test' } : { data: [], nextCursor: null }
  const line = JSON.stringify({ jsonrpc: '2.0', id: value.id, result }) + '\n'
  output.write(line.slice(0, 10))
  output.write(line.slice(10))
}

describe('local Codex metadata-only transport', () => {
  it('performs the handshake once, correlates requests and does not send turns', async () => {
    const { child, sent } = fakeServer(answer)
    const transport = await openCodexReadTransport(child, 500)
    expect(await transport.request('thread/list', { currentAccountOnly: true })).toEqual({
      data: [], nextCursor: null
    })
    expect(sent.map((v) => v.method)).toEqual(['initialize', 'initialized', 'thread/list'])
    expect(sent[0]?.params).toMatchObject({ clientInfo: { name: 'botloft' } })
    expect(sent[2]?.params).toEqual({ currentAccountOnly: true })
    // Verify the runtime boundary as well as the static type.
    await expect(transport.request('turn/start' as never, {})).rejects.toThrow(/read/i)
    await expect(transport.request('thread/read', { threadId: 'test', includeTurns: true })).rejects.toThrow(/metadata/i)
    expect(sent).toHaveLength(3)
    transport.close()
    expect(child.kill).toHaveBeenCalledOnce()
  })

  it('times out and closes only the spawned child when initialization does not finish', async () => {
    const { child } = fakeServer()
    await expect(openCodexReadTransport(child, 25)).rejects.toThrow(/timed out/i)
    expect(child.kill).toHaveBeenCalledOnce()
  })

  it('fails pending requests on exit rather than returning an empty list', async () => {
    const { child } = fakeServer((value, output) => {
      if (value.method === 'initialize') answer(value, output)
      if (value.method === 'thread/list') child.emit('exit', 1, null)
    })
    const transport = await openCodexReadTransport(child, 500)
    await expect(transport.request('thread/list', {})).rejects.toThrow(/closed/i)
    transport.close()
    expect(child.kill).not.toHaveBeenCalled()
  })
})
