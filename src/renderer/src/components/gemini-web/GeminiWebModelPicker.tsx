import { desktopCopy, useDesktopLocale } from '@/lib/desktopCopy'
import { useCallback, useEffect, useState } from 'react'
import { Check, ChevronDown, RefreshCw, Sparkles } from 'lucide-react'
import type { GeminiWebModelView } from '@shared/ipc'
import { cn } from '@/lib/cn'
import { useBotStore } from '@/store/botStore'

function storageKey(accountId: string): string {
  return `botloft.geminiWebModel.${accountId}`
}

function readStoredModelId(accountId: string): string {
  try {
    return localStorage.getItem(storageKey(accountId)) ?? ''
  } catch {
    return ''
  }
}

function writeStoredModelId(accountId: string, modelId: string): void {
  try {
    if (modelId) localStorage.setItem(storageKey(accountId), modelId)
    else localStorage.removeItem(storageKey(accountId))
  } catch {
    /* ignore storage errors */
  }
}

export function GeminiWebModelPicker({ accountId }: { accountId: string }) {
  useDesktopLocale()
  const status = useBotStore((s) => s.accounts[accountId]?.status)
  const [models, setModels] = useState<GeminiWebModelView[]>([])
  const [selectedId, setSelectedId] = useState<string>(() => readStoredModelId(accountId))
  const [open, setOpen] = useState(false)
  const [loading, setLoading] = useState(false)

  const syncPrefToMain = useCallback(async (modelId: string) => {
    const gw = typeof window !== 'undefined' ? window.electron?.geminiWeb : undefined
    if (!gw?.rpc) return
    await gw.rpc({ accountId, action: 'setPrefs', modelId }).catch(() => undefined)
  }, [accountId])

  const refreshModels = useCallback(async (forceRefresh = false) => {
    const gw = typeof window !== 'undefined' ? window.electron?.geminiWeb : undefined
    if (!gw?.rpc) return
    setLoading(true)
    try {
      const res = await gw.rpc({ accountId, action: 'listModels', forceRefresh })
      if (res.ok && Array.isArray(res.data)) {
        const list = res.data as GeminiWebModelView[]
        setModels(list)
        const stored = readStoredModelId(accountId)
        if (stored && list.some((m) => m.id === stored)) {
          setSelectedId(stored)
          await syncPrefToMain(stored)
        }
      }
    } catch {
      /* ignore transient fetch failures */
    } finally {
      setLoading(false)
    }
  }, [accountId, syncPrefToMain])

  useEffect(() => {
    const stored = readStoredModelId(accountId)
    setSelectedId(stored)
    if (stored) void syncPrefToMain(stored)
    if (status === 'online' || status === 'busy') {
      void refreshModels(false)
    }
  }, [accountId, status, refreshModels, syncPrefToMain])

  useEffect(() => {
    if (!open) return
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(false)
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open])

  if (status !== 'online' && status !== 'busy') return null

  const active = models.find((m) => m.id === selectedId)
  const label = active?.displayName || desktopCopy('自动模型', 'Auto model')

  const selectModel = (modelId: string) => {
    setSelectedId(modelId)
    writeStoredModelId(accountId, modelId)
    void syncPrefToMain(modelId)
    setOpen(false)
  }

  return (
    <div className="no-drag relative">
      <button
        type="button"
        onClick={() => setOpen((v) => !v)}
        aria-expanded={open}
        title={desktopCopy('切换 Gemini 网页版模型', 'Switch Gemini Web model')}
        className={cn(
          'press flex h-7 max-w-[200px] items-center gap-1.5 rounded-full border border-line bg-surface/80 px-2.5 text-[11.5px] font-medium text-ink transition-colors hover:bg-hover',
          open && 'border-accent-600/50 bg-hover'
        )}
      >
        <Sparkles className="size-3 shrink-0 text-accent-600" aria-hidden />
        <span className="truncate">{label}</span>
        <ChevronDown className={cn('size-3 shrink-0 text-ink-muted transition-transform', open && 'rotate-180')} aria-hidden />
      </button>

      {open && (
        <>
          <div className="fixed inset-0 z-30" onClick={() => setOpen(false)} aria-hidden />
          <div
            role="menu"
            className="absolute top-full left-0 z-40 mt-1.5 w-64 overflow-hidden rounded-xl border border-line-strong bg-main p-1 shadow-float"
          >
            <div className="flex items-center justify-between px-2 py-1 text-[10.5px] font-medium text-ink-muted">
              <span>{desktopCopy('Gemini 网页版模型', 'Gemini Web Models')}</span>
              <button
                type="button"
                onClick={() => void refreshModels(true)}
                disabled={loading}
                className="inline-flex items-center gap-1 rounded px-1 py-0.5 hover:bg-hover hover:text-ink"
              >
                <RefreshCw className={cn('size-2.5', loading && 'animate-spin')} />
                {desktopCopy('刷新', 'Refresh')}
              </button>
            </div>
            <button
              type="button"
              role="menuitemradio"
              aria-checked={!selectedId}
              onClick={() => selectModel('')}
              className="flex w-full items-center gap-2 rounded-lg px-2 py-1.5 text-left text-[12px] text-ink hover:bg-hover"
            >
              <Check className={cn('size-3.5 shrink-0 text-accent-600', selectedId ? 'opacity-0' : 'opacity-100')} />
              <div className="min-w-0 flex-1">
                <div className="truncate font-medium">{desktopCopy('自动（服务端默认）', 'Auto (server default)')}</div>
              </div>
            </button>
            {models.map((model) => {
              const checked = model.id === selectedId
              return (
                <button
                  key={model.id}
                  type="button"
                  role="menuitemradio"
                  aria-checked={checked}
                  onClick={() => selectModel(model.id)}
                  className="flex w-full items-start gap-2 rounded-lg px-2 py-1.5 text-left text-[12px] text-ink hover:bg-hover"
                >
                  <Check className={cn('mt-0.5 size-3.5 shrink-0 text-accent-600', checked ? 'opacity-100' : 'opacity-0')} />
                  <div className="min-w-0 flex-1">
                    <div className="truncate font-medium">{model.displayName}</div>
                    {model.description && (
                      <div className="truncate text-[10.5px] text-ink-muted">{model.description}</div>
                    )}
                  </div>
                </button>
              )
            })}
            {models.length === 0 && !loading && (
              <div className="px-2.5 py-2 text-[11px] text-ink-muted">
                {desktopCopy('暂无可用模型列表，点击刷新重试', 'No models loaded yet. Click Refresh to retry.')}
              </div>
            )}
          </div>
        </>
      )}
    </div>
  )
}
