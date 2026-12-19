import { posix, win32 } from 'node:path'

/** Bind to the selected, initialized Codex app-server instance in the desktop process. */
export type CodexReadRequest = (
  method: 'thread/list' | 'thread/read',
  params: Readonly<Record<string, string | number | boolean>>
) => Promise<unknown>

export interface CodexThreadOverview {
  id: string
  title: string | null
  updatedAt: number | null
}

export interface CodexThreadPage {
  threads: CodexThreadOverview[]
  nextCursor: string | null
}

function object(value: unknown): Record<string, unknown> | null {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null
}

function projectKey(value: string): string | null {
  if (value.includes('\0')) return null
  if (/^[a-z]:[/\\]/i.test(value) || /^\\\\[^\\]+\\[^\\]+/.test(value)) {
    // Do not fold the directory segments: some Windows directories are case-sensitive.
    return 'win:' + win32.normalize(value).replace(/^[A-Z]:/, (d) => d.toLowerCase()).replace(/\\$/, '')
  }
  if (!value.startsWith('/')) return null
  return 'posix:' + posix.normalize(value).replace(/\/$/, '')
}

const MAX_PAGE = 50
const MAX_DISCOVERED = 500

/**
 * One reader per authenticated desktop transport and explicitly chosen project.
 * No commands, background jobs, key access, resume, or transcript storage here.
 */
export class CodexThreadReader {
  private readonly key: string
  private readonly discovered = new Set<string>()

  constructor(
    private readonly request: CodexReadRequest,
    private readonly projectRoot: string
  ) {
    const key = projectKey(projectRoot)
    if (!key || /^[^:]+:$/.test(key) || /^win:[a-z]:$/.test(key)) {
      throw new Error('Choose an absolute Codex project directory, not a volume root.')
    }
    this.key = key
  }

  async list(cursor?: string, requestedLimit = 25): Promise<CodexThreadPage> {
    if (cursor !== undefined && (!cursor.trim() || cursor.length > 4096)) {
      throw new Error('Invalid Codex thread cursor.')
    }
    const limit = Number.isFinite(requestedLimit)
      ? Math.max(1, Math.min(MAX_PAGE, Math.trunc(requestedLimit)))
      : 25
    const result = object(await this.request('thread/list', {
      cwd: this.projectRoot,
      ...(cursor === undefined ? {} : { cursor }),
      limit,
      archived: false,
      currentAccountOnly: true
    }))
    if (!result || !Array.isArray(result.data)) throw new Error('Invalid Codex thread list response.')
    const nextCursor = result.nextCursor
    if (nextCursor !== null && (
      typeof nextCursor !== 'string' || !nextCursor.trim() || nextCursor.length > 4096 || nextCursor === cursor
    )) {
      throw new Error('Invalid or repeated Codex thread cursor.')
    }
    const threads: CodexThreadOverview[] = []
    const pageIds = new Set<string>()
    for (const row of result.data.slice(0, MAX_PAGE)) {
      const thread = this.overview(row)
      if (!thread || pageIds.has(thread.id)) continue
      pageIds.add(thread.id)
      threads.push(thread)
      this.discovered.delete(thread.id)
      this.discovered.add(thread.id)
      if (this.discovered.size > MAX_DISCOVERED) {
        const oldest = this.discovered.values().next().value
        if (oldest !== undefined) this.discovered.delete(oldest)
      }
    }
    return { threads, nextCursor }
  }

  async read(threadId: string): Promise<CodexThreadOverview | null> {
    if (!this.discovered.has(threadId)) return null
    const result = object(await this.request('thread/read', { threadId, includeTurns: false }))
    if (!result || !object(result.thread)) throw new Error('Invalid Codex thread read response.')
    const thread = this.overview(result.thread)
    return thread?.id === threadId ? thread : null
  }

  private overview(value: unknown): CodexThreadOverview | null {
    const row = object(value)
    if (!row || typeof row.id !== 'string' || !row.id.trim() || row.id.length > 200 ||
      typeof row.cwd !== 'string' || projectKey(row.cwd) !== this.key) return null
    return {
      id: row.id,
      title: typeof row.name === 'string' ? row.name.trim().slice(0, 240) || null : null,
      updatedAt: typeof row.updatedAt === 'number' && Number.isFinite(row.updatedAt) ? row.updatedAt : null
    }
  }
}
