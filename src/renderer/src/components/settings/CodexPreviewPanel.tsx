import { useState } from 'react'
import { codexPreviewEmptyMessage, type CodexPreviewResult } from '@shared/codexPreview'
import { Button } from '@/components/ui/Button'
import { getBridge } from '@/lib/bridge'
import { useT } from '@/lib/i18n'

export function CodexPreviewPanel() {
  const t = useT()
  const bridge = getBridge()?.codexPreview
  const [busy, setBusy] = useState(false)
  const [result, setResult] = useState<CodexPreviewResult | null>(null)

  if (!bridge) return null

  const preview = async () => {
    if (busy) return
    setBusy(true)
    setResult(null)
    try {
      setResult(await bridge.previewProject())
    } catch {
      setResult({ status: 'error', message: t('Could not open the local Codex preview.') })
    } finally {
      setBusy(false)
    }
  }

  return (
    <section className="space-y-3 rounded-xl border border-border-subtle p-4">
      <div>
        <h3 className="text-sm font-semibold">{t('Local Codex sessions (preview)')}</h3>
        <p className="mt-1 text-xs text-text-muted">
          {t('Choose a project and the installed Codex CLI. This lists existing sessions only; it cannot send messages or take over a chat.')}
        </p>
      </div>
      <Button disabled={busy} onClick={() => void preview()}>
        {busy ? t('Reading sessions…') : t('Choose project and list sessions')}
      </Button>
      {result?.status === 'error' && <p role="alert" className="text-sm">{t(result.message)}</p>}
      {result?.status === 'ok' && (
        <div className="space-y-2" aria-live="polite">
          {result.threads.length ? (
            <ul className="max-h-64 space-y-2 overflow-auto text-sm">
              {result.threads.map((thread) => (
                <li key={thread.id}>
                  <div className="break-words">{thread.title ?? t('Untitled Codex session')}</div>
                  <code className="break-all text-xs text-text-muted">{thread.id}</code>
                </li>
              ))}
            </ul>
          ) : <p className="text-sm text-text-muted">{t(codexPreviewEmptyMessage(result.hasMore))}</p>}
          {result.hasMore && <p className="text-xs text-text-muted">{t('Showing the first page only.')}</p>}
        </div>
      )}
    </section>
  )
}
