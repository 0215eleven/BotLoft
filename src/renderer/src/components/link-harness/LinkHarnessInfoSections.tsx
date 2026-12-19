import { useEffect, useState } from 'react'
import { FolderOpen, Laptop, Plus, Radio, RefreshCw, ShieldCheck } from 'lucide-react'
import type { LinkHarnessConfig, LinkHarnessSession } from '@shared/linkHarness'
import { Button } from '@/components/ui/Button'
import { getBridge } from '@/lib/bridge'
import { cn } from '@/lib/cn'
import { useBotStore } from '@/store/botStore'

export function LinkHarnessAccountSection({
  botId,
  accountId
}: {
  botId: string
  accountId: string
}) {
  const [config, setConfig] = useState<LinkHarnessConfig | null>(null)
  const [busy, setBusy] = useState(false)
  const bot = useBotStore((s) => s.bots.find((b) => b.id === botId))
  const sessions = useBotStore((s) => s.linkHarnessSessions[botId] ?? [])
  const setTakeover = useBotStore((s) => s.setLinkHarnessTakeover)
  const refreshSessions = useBotStore((s) => s.refreshLinkHarnessSessions)

  const activeSession = sessions.find((s) => s.id === bot?.activeSessionId)

  useEffect(() => {
    let cancelled = false
    void getBridge()
      ?.linkHarness?.authStatus(accountId, false)
      .then((res) => {
        if (!cancelled && res.config) setConfig(res.config)
      })
      .catch(() => undefined)
    return () => {
      cancelled = true
    }
  }, [accountId])

  const toggleTakeover = async () => {
    if (!bot?.activeSessionId) return
    setBusy(true)
    try {
      await setTakeover(botId, !activeSession?.takeover)
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="space-y-2.5 rounded-lg border border-line bg-surface p-3">
      <div className="flex items-center justify-between gap-2">
        <div className="flex items-center gap-2 min-w-0">
          <Laptop className="size-4 shrink-0 text-accent-600" />
          <div className="min-w-0">
            <div className="truncate text-xs font-semibold text-ink">
              {config?.connectorName || '本机 Connector'} ·{' '}
              {config?.runtimeName || config?.runtimeType || 'Agent'}
            </div>
            <div className="truncate text-[11px] text-ink-muted">
              {config?.serverUrl || 'Link Harness /api/v2'}
            </div>
          </div>
        </div>
        <Button
          size="sm"
          disabled={busy}
          onClick={() => void refreshSessions(botId)}
          title="刷新电脑端会话"
        >
          <RefreshCw className="size-3.5" />
        </Button>
      </div>

      {bot?.activeSessionId && (
        <div className="flex items-center justify-between gap-2 rounded-md bg-sunken/70 px-2.5 py-2 text-xs">
          <div className="flex items-center gap-1.5 min-w-0">
            <Radio
              className={cn(
                'size-3.5 shrink-0',
                activeSession?.takeover ? 'text-status-online' : 'text-ink-muted'
              )}
            />
            <span className="truncate font-medium text-ink">
              {activeSession?.takeover ? '已接管当前电脑会话' : '观察模式（发消息将自动接管）'}
            </span>
          </div>
          <Button
            size="sm"
            variant={activeSession?.takeover ? 'secondary' : 'primary'}
            disabled={busy}
            onClick={() => void toggleTakeover()}
          >
            {activeSession?.takeover ? '释放' : '接管'}
          </Button>
        </div>
      )}
    </div>
  )
}

export function LinkHarnessSessionsSection({
  botId,
  accountId
}: {
  botId: string
  accountId: string
}) {
  const bot = useBotStore((s) => s.bots.find((b) => b.id === botId))
  const sessions = useBotStore((s) => s.linkHarnessSessions[botId] ?? [])
  const refreshSessions = useBotStore((s) => s.refreshLinkHarnessSessions)
  const switchSession = useBotStore((s) => s.switchLinkHarnessSession)
  const startNewSession = useBotStore((s) => s.startNewLinkHarnessSession)
  const [loading, setLoading] = useState(false)

  useEffect(() => {
    setLoading(true)
    void refreshSessions(botId).finally(() => setLoading(false))
  }, [botId, accountId, refreshSessions])

  const handleSelect = (session: LinkHarnessSession, takeover?: boolean) => {
    void switchSession(botId, session.id, takeover)
  }

  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between">
        <span className="text-xs font-medium text-ink-secondary">
          电脑端 Agent 会话 ({sessions.length})
        </span>
        <div className="flex items-center gap-1.5">
          <Button
            size="sm"
            onClick={() => {
              setLoading(true)
              void refreshSessions(botId).finally(() => setLoading(false))
            }}
            disabled={loading}
          >
            <RefreshCw className={cn('size-3', loading && 'animate-spin')} />
          </Button>
          <Button size="sm" onClick={() => startNewSession(botId)}>
            <Plus className="size-3" />
            <span>新会话</span>
          </Button>
        </div>
      </div>

      {sessions.length === 0 ? (
        <div className="rounded-lg border border-dashed border-line px-3 py-4 text-center text-xs text-ink-muted">
          {loading ? '正在拉取电脑端会话…' : '暂无进行中的会话，直接发送消息即可在电脑上创建新会话'}
        </div>
      ) : (
        <ul className="space-y-1.5">
          {sessions.slice(0, 30).map((session) => {
            const active = bot?.activeSessionId === session.id
            const title = session.title?.trim() || session.cwd?.split(/[\\/]/).filter(Boolean).pop() || session.id.slice(0, 12)
            return (
              <li
                key={session.id}
                className={cn(
                  'rounded-lg border px-2.5 py-2 text-xs transition-colors',
                  active
                    ? 'border-accent-400 bg-accent-50/60'
                    : 'border-line bg-surface hover:bg-sunken/60'
                )}
              >
                <button
                  type="button"
                  onClick={() => handleSelect(session)}
                  className="w-full text-left"
                >
                  <div className="flex items-center justify-between gap-2">
                    <span className="truncate font-medium text-ink">{title}</span>
                    <span className="shrink-0 flex items-center gap-1">
                      {session.takeover && (
                        <span className="inline-flex items-center gap-0.5 rounded bg-status-online/15 px-1.5 py-0.5 text-[10px] font-medium text-status-online">
                          <ShieldCheck className="size-2.5" />
                          已接管
                        </span>
                      )}
                      {session.status === 'running' && (
                        <span className="rounded bg-accent-100 px-1.5 py-0.5 text-[10px] font-medium text-accent-700">
                          运行中
                        </span>
                      )}
                    </span>
                  </div>
                  {session.cwd && (
                    <div className="mt-1 flex items-center gap-1 truncate text-[11px] text-ink-muted">
                      <FolderOpen className="size-3 shrink-0" />
                      <span className="truncate">{session.cwd}</span>
                    </div>
                  )}
                </button>
                {!session.takeover && (
                  <div className="mt-1.5 flex justify-end">
                    <button
                      type="button"
                      onClick={() => handleSelect(session, true)}
                      className="text-[11px] font-medium text-accent-600 hover:underline"
                    >
                      切换并接管 →
                    </button>
                  </div>
                )}
              </li>
            )
          })}
        </ul>
      )}
    </div>
  )
}
