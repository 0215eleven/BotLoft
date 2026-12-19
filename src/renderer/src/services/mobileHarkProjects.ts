import {
  HARK_PENDING_PROJECT_TTL_MS,
  HARK_PROJECTS_MIN_REFRESH_GAP_MS,
  harkProjects,
  mergePendingHarkProjects,
  prunePendingHarkProjects,
  type HarkPendingProject,
  type HarkProject
} from '@shared/harkProjects'
import type { HarkRpcRequest, HarkRpcResponse } from '@shared/ipc'
import type { MobileSyncedBot, MobileSyncedHarkProject, MobileWorkspaceSnapshot } from '@shared/mobileSync'

type Rpc = (request: HarkRpcRequest) => Promise<HarkRpcResponse | undefined> | undefined

/**
 * Hark project lists for paired phones. The phone cannot reach Hark itself (it rides the
 * desktop's signed-in session over Mobile Sync), so the desktop fetches each Hark account's
 * project list and decorates the snapshot's Hark bots with it (`harkProjects`). Switching and
 * creating projects come back as relay commands and run through the same store actions as the
 * desktop's project menu.
 */
export function createMobileHarkProjects(options: {
  rpc: Rpc
  onChange: () => void
  now?: () => number
}) {
  const now = options.now ?? Date.now
  let byAccount: Record<string, MobileSyncedHarkProject[]> = {}
  const serverRows = new Map<string, HarkProject[]>()
  const pending = new Map<string, HarkPendingProject[]>()
  const lastFetchAt = new Map<string, number>()
  const inFlight = new Map<string, Promise<void>>()

  let decoratedFrom: { bots: MobileSyncedBot[]; projects: typeof byAccount } | undefined
  let decoratedBots: MobileSyncedBot[] = []

  const publish = (accountId: string) => {
    const merged = mergePendingHarkProjects(serverRows.get(accountId) ?? [], pending.get(accountId) ?? [], now())
    const next: MobileSyncedHarkProject[] = merged.map((p) => ({
      id: p.id,
      title: p.title,
      ...(p.main ? { main: true } : {}),
      ...(p.archived ? { archived: true } : {})
    }))
    if (JSON.stringify(byAccount[accountId]) === JSON.stringify(next)) return
    byAccount = { ...byAccount, [accountId]: next }
    options.onChange()
  }

  const refresh = (accountId: string, force = false): Promise<void> => {
    if (!accountId) return Promise.resolve()
    const running = inFlight.get(accountId)
    if (running) return running
    if (!force && now() - (lastFetchAt.get(accountId) ?? 0) < HARK_PROJECTS_MIN_REFRESH_GAP_MS) {
      return Promise.resolve()
    }
    lastFetchAt.set(accountId, now())
    const task = (async () => {
      try {
        const result = await options.rpc({ accountId, op: 'listConversations' })
        if (!result?.ok) return
        const rows = harkProjects(result.data)
        serverRows.set(accountId, rows)
        pending.set(accountId, prunePendingHarkProjects(rows, pending.get(accountId) ?? [], now()))
        publish(accountId)
      } catch {
        /* keep the last list; the next refresh retries */
      } finally {
        inFlight.delete(accountId)
      }
    })()
    inFlight.set(accountId, task)
    return task
  }

  /** A project this desktop just created: show it before Hark's list catches up. */
  const addPending = (accountId: string, project: HarkPendingProject) => {
    const list = (pending.get(accountId) ?? []).filter((p) => p.id !== project.id)
    pending.set(accountId, [...list, project])
    publish(accountId)
  }

  /** Adds `harkProjects` to Hark bots; keeps array identity when nothing changed (patch diffing). */
  const decorate = (snapshot: MobileWorkspaceSnapshot): MobileWorkspaceSnapshot => {
    if (!decoratedFrom || decoratedFrom.bots !== snapshot.bots || decoratedFrom.projects !== byAccount) {
      const projects = byAccount
      decoratedFrom = { bots: snapshot.bots, projects }
      let changed = false
      const next = snapshot.bots.map((bot) => {
        const list = bot.platformId === 'hark' ? projects[bot.activeAccountId] : undefined
        if (!list) return bot
        changed = true
        return { ...bot, harkProjects: list }
      })
      decoratedBots = changed ? next : snapshot.bots
    }
    return decoratedBots === snapshot.bots ? snapshot : { ...snapshot, bots: decoratedBots }
  }

  return {
    refresh,
    addPending,
    decorate,
    pendingTtlMs: HARK_PENDING_PROJECT_TTL_MS,
    get projects() {
      return byAccount
    }
  }
}
