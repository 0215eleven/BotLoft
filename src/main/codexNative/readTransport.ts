import type { Readable, Writable } from 'node:stream'
import { LineSplitter } from '../lineSplitter'
import type { CodexReadRequest } from './threadReader'

interface CodexChild {
  stdin: Writable
  stdout: Readable
  on(event: 'error' | 'exit', listener: () => void): unknown
  kill(): unknown
}
type Pending = { resolve: (result: unknown) => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> }

export interface CodexReadTransport {
  request: CodexReadRequest
  close(): void
}

/** Owns a child launched for this preview, not the user's running Codex app. */
export async function openCodexReadTransport(child: CodexChild, timeoutMs = 6_000): Promise<CodexReadTransport> {
  const splitter = new LineSplitter(2 * 1024 * 1024)
  const pending = new Map<number, Pending>()
  let sequence = 0
  let closed = false

  const finish = (error: Error, stopChild: boolean) => {
    if (closed) return
    closed = true
    for (const entry of pending.values()) {
      clearTimeout(entry.timer)
      entry.reject(error)
    }
    pending.clear()
    if (stopChild) {
      child.stdin.end()
      child.kill()
    }
  }
  const close = () => finish(new Error('Codex preview is closed.'), true)
  const onFailure = () => finish(new Error('Could not communicate with the local Codex app-server.'), true)
  child.on('error', onFailure)
  child.on('exit', () => finish(new Error('Codex app-server closed before replying.'), false))
  child.stdin.on('error', onFailure)
  child.stdout.on('error', onFailure)
  child.stdout.setEncoding('utf8')
  child.stdout.on('data', (chunk: string) => {
    if (closed) return
    try {
      for (const line of splitter.lines(chunk)) {
        if (!line.trim()) continue
        const reply: unknown = JSON.parse(line)
        if (!reply || typeof reply !== 'object') continue
        const message = reply as Record<string, unknown>
        // Never answer server-originated requests (including approvals).
        if (typeof message.id !== 'number' || 'method' in message) continue
        const entry = pending.get(message.id)
        if (!entry) continue
        pending.delete(message.id)
        clearTimeout(entry.timer)
        if ('error' in message) {
          entry.reject(new Error('Codex rejected the metadata request. Check the installed CLI and login.'))
        } else if ('result' in message) {
          entry.resolve(message.result)
        } else {
          entry.reject(new Error('Codex returned an invalid metadata response.'))
        }
      }
    } catch {
      finish(new Error('Codex returned invalid or oversized metadata.'), true)
    }
  })

  const send = (body: Record<string, unknown>) => {
    if (closed) throw new Error('Codex preview is closed.')
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...body }) + '\n')
  }
  const call = (method: 'initialize' | 'thread/list' | 'thread/read', params: Record<string, unknown>) =>
    new Promise<unknown>((resolve, reject) => {
      if (closed) {
        reject(new Error('Codex preview is closed.'))
        return
      }
      const id = ++sequence
      const timer = setTimeout(() => finish(new Error('Codex metadata request timed out.'), true), timeoutMs)
      pending.set(id, { resolve, reject, timer })
      try {
        send({ id, method, params })
      } catch {
        onFailure()
      }
    })

  try {
    await call('initialize', { clientInfo: { name: 'botloft', title: 'BotLoft', version: '0.22.0' } })
    send({ method: 'initialized' })
  } catch (error) {
    close()
    throw error
  }
  return {
    async request(method, params) {
      if (method !== 'thread/list' && method !== 'thread/read') {
        throw new Error('Only Codex read operations are allowed.')
      }
      if (method === 'thread/read' && params.includeTurns !== false) {
        throw new Error('This preview only reads thread metadata.')
      }
      return call(method, params)
    },
    close
  }
}
