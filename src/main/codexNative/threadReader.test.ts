import { describe, expect, it, vi } from 'vitest'
import { CodexThreadReader, type CodexReadRequest } from './threadReader'

const root = 'G:\\Projects\\Game'
const mockThread = (id: string, cwd = root, name: string | null = 'Existing') => ({
  id, cwd, name, updatedAt: 1797690000, preview: 'must not be returned'
})

describe('native Codex read-only discovery', () => {
  it('uses account-scoped, bounded pages and preserves only native metadata', async () => {
    const request = vi.fn<CodexReadRequest>().mockResolvedValue({
      data: [mockThread('original'), mockThread('other', 'G:\\Projects\\Other')],
      nextCursor: 'next'
    })
    const client = new CodexThreadReader(request, root)
    expect(await client.list('start', 500)).toEqual({
      threads: [{ id: 'original', title: 'Existing', updatedAt: 1797690000 }],
      nextCursor: 'next'
    })
    expect(request).toHaveBeenCalledExactlyOnceWith('thread/list', {
      cwd: root, cursor: 'start', limit: 50, archived: false, currentAccountOnly: true
    })
  })

  it('reads only a discovered ID without loading turns', async () => {
    const request = vi.fn<CodexReadRequest>()
      .mockResolvedValueOnce({ data: [mockThread('same-id')], nextCursor: null })
      .mockResolvedValueOnce({ thread: mockThread('same-id', 'g:/Projects/Game', 'Renamed') })
    const client = new CodexThreadReader(request, root)
    expect(await client.read('unlisted')).toBeNull()
    expect(request).not.toHaveBeenCalled()
    await client.list()
    expect(await client.read('same-id')).toEqual({
      id: 'same-id', title: 'Renamed', updatedAt: 1797690000
    })
    expect(request).toHaveBeenLastCalledWith('thread/read', {
      threadId: 'same-id', includeTurns: false
    })
  })

  it('rejects IDs or project paths that no longer match', async () => {
    const request = vi.fn<CodexReadRequest>()
      .mockResolvedValueOnce({ data: [mockThread('same-id')], nextCursor: null })
      .mockResolvedValueOnce({ thread: mockThread('different-id') })
      .mockResolvedValueOnce({ thread: mockThread('same-id', 'G:\\Projects\\game') })
    const client = new CodexThreadReader(request, root)
    await client.list()
    expect(await client.read('same-id')).toBeNull()
    expect(await client.read('same-id')).toBeNull()
  })

  it('never treats malformed data or a repeated cursor as completion', async () => {
    const request = vi.fn<CodexReadRequest>()
      .mockResolvedValueOnce({ data: [], nextCursor: 'stalled' })
      .mockResolvedValueOnce({ data: [], nextCursor: null })
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce({})
    const client = new CodexThreadReader(request, '/tmp/pinned-project')
    await expect(client.list('stalled')).rejects.toThrow(/cursor/)
    expect(await client.list()).toEqual({ threads: [], nextCursor: null })
    await expect(client.list()).rejects.toThrow('offline')
    await expect(client.list()).rejects.toThrow(/Invalid Codex/)
  })

  it('requires an explicit absolute project path and keeps discovered IDs per reader', async () => {
    const request = vi.fn<CodexReadRequest>().mockResolvedValue({ data: [mockThread('only-first')], nextCursor: null })
    expect(() => new CodexThreadReader(request, 'relative/path')).toThrow(/absolute/)
    const first = new CodexThreadReader(request, root)
    const other = new CodexThreadReader(request, root)
    await first.list()
    expect(await other.read('only-first')).toBeNull()
    expect(request).toHaveBeenCalledTimes(1)
  })
})
