import { useEffect, useState } from 'react'
import { Laptop, Plus, Trash2 } from 'lucide-react'
import type { LinkHarnessConfig } from '@shared/linkHarness'
import { Button } from '@/components/ui/Button'
import { getBridge } from '@/lib/bridge'
import { useBotStore } from '@/store/botStore'
import { LinkHarnessConnectForm } from './LinkHarnessConnectForm'

export function LinkHarnessAccountsSettingsPanel() {
  const accounts = useBotStore((s) =>
    Object.values(s.accounts).filter((a) => a.platformId === 'link-harness')
  )
  const bots = useBotStore((s) => s.bots)
  const connectAccount = useBotStore((s) => s.connectAccount)
  const signOutAccount = useBotStore((s) => s.signOutAccount)
  const [configs, setConfigs] = useState<Record<string, LinkHarnessConfig | null>>({})
  const [editingId, setEditingId] = useState<string | null>(null)

  useEffect(() => {
    const api = getBridge()?.linkHarness
    if (!api) return
    let cancelled = false
    void Promise.all(
      accounts.map(async (acc) => {
        const st = await api.authStatus(acc.id, false).catch(() => null)
        return [acc.id, st?.config ?? null] as const
      })
    ).then((entries) => {
      if (!cancelled) setConfigs(Object.fromEntries(entries))
    })
    return () => {
      cancelled = true
    }
  }, [accounts])

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between gap-3">
        <div>
          <h2 className="text-base font-semibold text-ink">Link Harness（本机 Agent 接管）</h2>
          <p className="mt-0.5 text-xs text-ink-muted">
            连接你现有的 Link Harness 服务器（/api/v2 + WSS），将电脑上运行的 Codex、Claude Code、Antigravity 等本地 Agent 会话接入 BotLoft 桌面端与手机端。
          </p>
        </div>
        <Button
          variant="primary"
          size="sm"
          onClick={() => useBotStore.getState().setAddBotOpen(true, 'link-harness')}
        >
          <Plus className="size-3.5" />
          <span>添加本地 Agent</span>
        </Button>
      </div>

      {accounts.length === 0 ? (
        <div className="rounded-xl border border-dashed border-line bg-surface/60 px-5 py-8 text-center text-sm text-ink-muted">
          尚未绑定任何 Link Harness 账号或本地 Agent，点击右上角「添加本地 Agent」开始配置。
        </div>
      ) : (
        <div className="space-y-3">
          {accounts.map((acc) => {
            const cfg = configs[acc.id]
            const linkedBots = bots.filter(
              (b) => b.platformId === 'link-harness' && b.accountIds.includes(acc.id)
            )
            const isEditing = editingId === acc.id
            return (
              <div
                key={acc.id}
                className="rounded-xl border border-line bg-surface p-4 space-y-3"
              >
                <div className="flex items-center justify-between gap-3">
                  <div className="flex items-center gap-2.5 min-w-0">
                    <div className="grid size-9 shrink-0 place-items-center rounded-lg bg-accent-50 text-accent-700">
                      <Laptop className="size-4" />
                    </div>
                    <div className="min-w-0">
                      <div className="truncate text-sm font-semibold text-ink">
                        {acc.displayName}
                      </div>
                      <div className="truncate text-xs text-ink-muted">
                        {cfg?.serverUrl || acc.handle || '未配置服务器'}
                        {cfg?.connectorName ? ` · ${cfg.connectorName}` : ''}
                        {cfg?.runtimeName || cfg?.runtimeType
                          ? ` · ${cfg.runtimeName || cfg.runtimeType}`
                          : ''}
                      </div>
                    </div>
                  </div>

                  <div className="flex items-center gap-2 shrink-0">
                    <Button
                      size="sm"
                      onClick={() => setEditingId(isEditing ? null : acc.id)}
                    >
                      {isEditing ? '收起' : '编辑连接'}
                    </Button>
                    <Button
                      size="sm"
                      onClick={() => void connectAccount(acc.id)}
                    >
                      重连
                    </Button>
                    <Button
                      size="sm"
                      onClick={() => void signOutAccount(acc.id)}
                      title="退出并清除令牌"
                    >
                      <Trash2 className="size-3.5" />
                    </Button>
                  </div>
                </div>

                {linkedBots.length > 0 && (
                  <div className="flex flex-wrap gap-1.5 text-xs text-ink-muted">
                    {linkedBots.map((b) => (
                      <span
                        key={b.id}
                        className="rounded-md bg-sunken px-2 py-0.5 text-ink-secondary"
                      >
                        {b.name}
                      </span>
                    ))}
                  </div>
                )}

                {isEditing && (
                  <div className="border-t border-line pt-3">
                    <LinkHarnessConnectForm
                      accountId={acc.id}
                      initial={cfg}
                      onSaved={async (result) => {
                        setConfigs((prev) => ({ ...prev, [acc.id]: result.config }))
                        setEditingId(null)
                        await connectAccount(acc.id)
                      }}
                    />
                  </div>
                )}
              </div>
            )
          })}
        </div>
      )}
    </div>
  )
}
