import { desktopCopy, desktopNotice, useDesktopLocale } from '@/lib/desktopCopy'
import { CodexPreviewPanel } from '@/components/settings/CodexPreviewPanel'
import { GeminiConnectForm } from '@/components/gemini/GeminiConnectForm'
import { useCallback, useEffect, useId, useLayoutEffect, useRef, useState, type KeyboardEvent, type RefObject } from 'react'
import { getPlatform } from '@adapters/platforms'
import { adapterRegistry } from '@adapters/registry'
import type { PlatformId } from '@adapters/types'
import { createId } from '@shared/id'
import { Camera, ChevronLeft, ChevronRight, ExternalLink, ListPlus, Plus, RefreshCw, Terminal } from 'lucide-react'
import { MuseBatchImport } from './MuseBatchImport'
import { splitAddAgentPlatforms } from './addAgentVisibility'
import { ArkRelayOrbSvg } from '@/components/ui/ArkGlyphs'
import { BotAvatar } from '@/components/ui/Avatar'
import { Button } from '@/components/ui/Button'
import { Dialog } from '@/components/ui/Dialog'
import { IconButton } from '@/components/ui/IconButton'
import { PlatformGlyph } from '@/components/ui/PlatformGlyph'
import { Select } from '@/components/ui/Select'
import { NEW_ROOM_ID } from '@/rooms/roomExport'
import { useMorphHeight } from '@/hooks/useMorphHeight'
import { usePlatformLogin } from '@/hooks/usePlatformLogin'
import { avatarFromFile } from '@/lib/avatarImage'
import { getBridge } from '@/lib/bridge'
import { importHarkCredentialsForAccount } from '@/lib/harkCredentialImport'
import { cn } from '@/lib/cn'
import { useBotStore } from '@/store/botStore'
import { BLANK_TEMPLATE, BOT_TEMPLATES, localizeTemplate, type BotTemplate } from '@/data/botTemplates'
import { useT, t as tStatic } from '@/lib/i18n'
import { usePrefsStore } from '@/store/prefsStore'

const NAME_MAX = 40

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : tStatic('Something went wrong.')
}

/** "Meta Muse", then "Meta Muse 2", … — never clashes with an existing bot. */
function freshName(base: string, taken: readonly string[]): string {
  const lower = new Set(taken.map((name) => name.toLowerCase()))
  if (!lower.has(base.toLowerCase())) return base
  for (let n = 2; ; n++) if (!lower.has(`${base} ${n}`.toLowerCase())) return `${base} ${n}`
}

export function AddBotDialog() {
  const open = useBotStore((s) => s.addBotOpen)
  const key = useBotStore((s) => s.addBotKey)
  if (key === 0) return null
  return <AddBotFlow key={key} wizardId={key} open={open} />
}

export default AddBotDialog

function AddBotFlow({ open, wizardId }: { open: boolean; wizardId: number }) {
  useDesktopLocale()
  const addBot = useBotStore((s) => s.addBot)
  const bots = useBotStore((s) => s.bots)
  const accounts = useBotStore((s) => s.accounts)
  const syncGrokAccountBots = useBotStore((s) => s.syncGrokAccountBots)
  const selectBot = useBotStore((s) => s.selectBot)
  const initialPlatform = useBotStore((s) => s.addBotInitialPlatform)
  const botId = useRef(createId('bot')).current
  const login = usePlatformLogin(botId)
  const listRef = useRef<HTMLUListElement>(null)
  const morph = useMorphHeight<HTMLDivElement>()
  const created = useRef(false)
  const grokSyncedRef = useRef(false)
  const [template, setTemplate] = useState<BotTemplate>(BLANK_TEMPLATE)
  const [batch, setBatch] = useState(false)
  const [batchBusy, setBatchBusy] = useState(false)
  const [grokAccountChoiceOpen, setGrokAccountChoiceOpen] = useState(false)
  const [grokSyncError, setGrokSyncError] = useState<string>()
  const [geminiOpen, setGeminiOpen] = useState(false)
  const [codexPreviewOpen, setCodexPreviewOpen] = useState(false)
  const activeGeminiAccount = useRef<string | null>(null)
  activeGeminiAccount.current = geminiOpen ? login.accountId : null
  const { phase } = login
  const t = useT()
  const locale = usePrefsStore((s) => s.locale)

  const isCurrentWizard = useCallback(() => {
    const state = useBotStore.getState()
    return state.addBotOpen && state.addBotKey === wizardId
  }, [wizardId])
  const onClose = useCallback(() => {
    if (isCurrentWizard()) useBotStore.getState().setAddBotOpen(false)
  }, [isCurrentWizard])

  const liveGrokAccounts = Object.values(accounts).filter(
    (a) =>
      a.platformId === 'grok' &&
      (a.status === 'online' || a.status === 'busy' || a.status === 'attention')
  )

  // If opened with `initialPlatform === 'grok'` (e.g. from onboarding or CLI `--open-grok-login`),
  // jump straight into Grok login or account picker automatically!
  const autoStartedRef = useRef(false)
  useEffect(() => () => {
    autoStartedRef.current = false
  }, [])
  useEffect(() => {
    if (!open || !isCurrentWizard() || autoStartedRef.current || !initialPlatform) return
    if (initialPlatform === 'grok') {
      autoStartedRef.current = true
      if (liveGrokAccounts.length > 0) {
        setGrokAccountChoiceOpen(true)
      } else {
        login.start('grok')
      }
    } else if (initialPlatform === 'gemini') {
      autoStartedRef.current = true
      setGeminiOpen(true)
    } else if (initialPlatform === 'antigravity') {
      autoStartedRef.current = true
      login.start('antigravity')
    } else if (initialPlatform === 'gemini-web') {
      autoStartedRef.current = true
      login.start('gemini-web')
    } else if (initialPlatform === 'cue') {
      autoStartedRef.current = true
      login.start('cue')
    }
  }, [open, initialPlatform, isCurrentWizard, liveGrokAccounts.length])

  // Grok Bot: 1 account = many server-side Bots. As soon as sign-in completes,
  // sync all Bots under that Grok account into the left sidebar and close!
  useEffect(() => {
    if (!open || !isCurrentWizard() || phase.kind !== 'signed-in' || phase.platformId !== 'grok' || grokSyncedRef.current) return
    grokSyncedRef.current = true
    const accountId = login.accountId
    login.keep()
    created.current = true
    void syncGrokAccountBots(accountId, { includeDismissed: true }).then(
      () => {
        if (!isCurrentWizard()) return
        const first = useBotStore.getState().bots.find(
          (bot) => bot.platformId === 'grok' && bot.accountIds.includes(accountId)
        )
        if (first) selectBot(first.id)
        onClose()
      },
      (error: unknown) => {
        if (isCurrentWizard()) setGrokSyncError(errorMessage(error))
      }
    )
  }, [open, phase, login, syncGrokAccountBots, selectBot, isCurrentWizard, onClose])

  const confirmLeaveBatch = () =>
    !batch ||
    !batchBusy ||
    window.confirm(
      t('Batch import is still running. Leaving cancels the unfinished accounts. Leave anyway?')
    )

  const close = () => {
    if (!isCurrentWizard() || !confirmLeaveBatch()) return
    login.discard()
    onClose()
  }

  const handlePickPlatform = (platformId: PlatformId) => {
    if (platformId === 'grok' && liveGrokAccounts.length > 0) {
      setGrokAccountChoiceOpen(true)
      return
    }
    if (platformId === 'gemini') {
      setGeminiOpen(true)
      return
    }
    login.start(platformId)
  }

  const finish = (platformId: PlatformId, name: string, avatar: string | undefined) => {
    if (!isCurrentWizard()) return
    login.keep()
    created.current = true
    if (platformId === 'cue') {
      const store = useBotStore.getState()
      const existingCueBot = store.bots.find(
        (b) => b.platformId === 'cue' && b.accountIds.includes(login.accountId)
      )
      if (existingCueBot) {
        if (name.trim()) store.renameBot(existingCueBot.id, name)
        if (avatar) store.setBotAvatar(existingCueBot.id, avatar)
        selectBot(existingCueBot.id)
        onClose()
        void store.connectAccount(login.accountId)
        return
      }
    }
    const picked = localizeTemplate(template, locale)
    addBot({
      id: botId,
      platformId,
      name,
      avatar,
      emoji: picked.emoji,
      description: picked.id === 'blank' ? undefined : picked.description,
      notes: picked.starter ? `${t('Starter brief')}（${picked.name}）:\n${picked.starter}` : undefined,
      accounts: [
        {
          key: login.accountId,
          accountId: login.accountId,
          displayName: name,
          handle: ''
        }
      ]
    })
    if (platformId === 'cue') {
      void useBotStore.getState().connectAccount(login.accountId)
    }
  }

  const platform = phase.kind === 'idle' ? undefined : getPlatform(phase.platformId)
  const title = codexPreviewOpen
    ? t('Local Codex sessions (preview)')
    : batch
    ? t('Batch import Muse accounts')
    : geminiOpen ? t('Configure Gemini connection')
    : grokAccountChoiceOpen && phase.kind === 'idle'
          ? desktopCopy("添加 Grok Bot", "Add Grok Bot")
          : phase.kind === 'idle'
            ? t('New bot')
            : phase.kind === 'waiting'
              ? t('Sign in to {name}', { name: platform!.name })
              : phase.platformId === 'grok'
                ? desktopCopy("正在同步 Grok Bot 名单…", "Syncing Grok bots…")
                : t('Set up your bot')

  return (
    <Dialog
      open={open}
      onOpenChange={(next) => !next && close()}
      title={title}
      className={batch ? 'w-[min(92vw,520px)]' : 'w-[min(92vw,440px)]'}
      headerStart={
        codexPreviewOpen ? (
          <IconButton label={t('Back')} size="sm" onClick={() => setCodexPreviewOpen(false)}>
            <ChevronLeft />
          </IconButton>
        ) : batch ? (
          <IconButton
            label={t('Back')}
            size="sm"
            onClick={() => confirmLeaveBatch() && setBatch(false)}
            className="-ml-1"
          >
            <ChevronLeft />
          </IconButton>
        ) : geminiOpen ? (
          <IconButton label={t('Back')} size="sm" onClick={() => { login.discard(); setGeminiOpen(false) }}>
            <ChevronLeft />
          </IconButton>
        ) : grokAccountChoiceOpen && phase.kind === 'idle' ? (
          <IconButton
            label={t('Back')}
            size="sm"
            onClick={() => setGrokAccountChoiceOpen(false)}
            className="-ml-1"
          >
            <ChevronLeft />
          </IconButton>
        ) : phase.kind === 'waiting' ? (
          <IconButton label={t('Back')} size="sm" onClick={login.discard} className="-ml-1">
            <ChevronLeft />
          </IconButton>
        ) : null
      }
      onOpenAutoFocus={(event) => {
        event.preventDefault()
        const preferred = listRef.current?.querySelector<HTMLButtonElement>(
          'button[data-initial-platform="true"]:not(:disabled)'
        )
        ;(preferred ?? listRef.current?.querySelector<HTMLButtonElement>('button:not(:disabled)'))?.focus()
      }}
      onCloseAutoFocus={(event) => {
        if (useBotStore.getState().addBotKey !== wizardId) {
          event.preventDefault()
          return
        }
        if (!created.current) return
        event.preventDefault()
        window.dispatchEvent(new Event('bothub:focus-composer'))
      }}
    >
      <div
        className="overflow-hidden transition-[height] duration-[420ms] ease-spring-shape motion-reduce:transition-none"
        style={{ height: morph.height }}
      >
        <div ref={morph.ref}>
          {batch && (
            <MuseBatchImport
              key="batch"
              onBusyChange={setBatchBusy}
              onDone={() => {
                created.current = true
                onClose()
              }}
            />
          )}
          {!batch && phase.kind === 'idle' && grokAccountChoiceOpen && (
            <GrokExistingAccountStep
              accounts={liveGrokAccounts}
              onCreated={(newBotId) => {
                if (!isCurrentWizard()) return
                created.current = true
                if (newBotId) selectBot(newBotId)
                onClose()
              }}
              onLoginNewAccount={() => {
                setGrokAccountChoiceOpen(false)
                login.start('grok')
              }}
            />
          )}
          {geminiOpen && <GeminiConnectForm accountId={login.accountId} onSaved={async () => {
            if (!isCurrentWizard() ||
                activeGeminiAccount.current !== login.accountId) {
              await getBridge()?.gemini?.clearAuth(login.accountId)
              return
            }
            finish('gemini', freshName('Google Gemini', bots.map((b) => b.name)), undefined)
          }} />}
          {codexPreviewOpen && <CodexPreviewPanel />}
          {!batch && phase.kind === 'idle' && !grokAccountChoiceOpen && !geminiOpen && !codexPreviewOpen && (
            <PlatformStep
              key="platform"
              listRef={listRef}
              initialPlatform={initialPlatform}
              error={phase.error}
              onPick={handlePickPlatform}
              onBatch={() => setBatch(true)}
              onPreviewCodex={getBridge()?.codexPreview ? () => setCodexPreviewOpen(true) : undefined}
              onCreateRoom={() => {
                close()
                useBotStore.getState().selectBot(NEW_ROOM_ID)
              }}
            />
          )}
          {!batch && phase.kind === 'waiting' && (
            <LoginWaiting
              key="login"
              platformId={phase.platformId}
              accountId={login.accountId}
              windowClosed={phase.windowClosed}
              onReopen={login.reopen}
              onImported={login.markSignedIn}
            />
          )}
          {!batch && phase.kind === 'signed-in' && phase.platformId === 'grok' && (
            <div className="flex flex-col items-center justify-center gap-3 py-8 text-center">
              {grokSyncError ? (
                <p className="text-[13.5px] text-status-error" role="alert">{grokSyncError}</p>
              ) : (
                <>
                  <RefreshCw className="size-5 animate-spin text-ink-secondary" />
                  <p className="text-[13.5px] text-ink-secondary">{desktopCopy("登录成功，正在将该账号下的全部 Grok Bot 同步到左侧列表…", "Signed in. Syncing this account’s Grok bots to the sidebar…")}</p>
                </>
              )}
            </div>
          )}
          {!batch && phase.kind === 'signed-in' && phase.platformId !== 'grok' && (
            <NameStep
              key="name"
              platformId={phase.platformId}
              isCurrentWizard={isCurrentWizard}
              template={template}
              onTemplate={setTemplate}
              defaultName={freshName(
                localizeTemplate(template, locale).name || getPlatform(phase.platformId).name,
                bots.map((b) => b.name)
              )}
              takenNames={bots.map((b) => b.name)}
              onDone={(name, avatar) => finish(phase.platformId, name, avatar)}
            />
          )}
        </div>
      </div>
    </Dialog>
  )
}

function GrokExistingAccountStep({
  accounts,
  onCreated,
  onLoginNewAccount
}: {
  accounts: Array<{ id: string; displayName: string; handle: string }>
  onCreated: (botId?: string) => void
  onLoginNewAccount: () => void
}) {
  useDesktopLocale()
  const syncGrokAccountBots = useBotStore((s) => s.syncGrokAccountBots)
  const bots = useBotStore((s) => s.bots)
  const [targetAccId, setTargetAccId] = useState(accounts[0]?.id ?? '')
  const [newName, setNewName] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const requestId = useRef(0)

  useLayoutEffect(() => () => {
    requestId.current++
  }, [])

  const handleCreateOnAccount = async () => {
    const trimmed = newName.trim()
    if (busy || !trimmed || !targetAccId) return
    const grok = getBridge()?.grok
    if (!grok?.rpc) return
    const request = ++requestId.current
    setBusy(true)
    setError('')
    try {
      const agentId = crypto.randomUUID()
      const res = await grok.rpc({
        accountId: targetAccId,
        op: 'call',
        method: 'CreateGrokBotAgent',
        params: {
          legacy_agent_id: agentId,
          agent_id: agentId,
          name: trimmed,
          title: trimmed,
          description: '',
          avatar_shape: 'sparkle',
          avatar_color: 'blue',
          harness: 2,
          create_intent: 1,
          create_caller: 5
        }
      })
      if (!res.ok) throw new Error(res.message || desktopCopy("创建失败", "Couldn’t create the bot."))
      await syncGrokAccountBots(targetAccId, { includeDismissed: true })
      if (requestId.current !== request) return
      const createdBot = useBotStore
        .getState()
        .bots.find((b) => b.platformId === 'grok' && b.selectedAgentId === agentId)
      onCreated(createdBot?.id)
    } catch (e) {
      if (requestId.current === request) setError(errorMessage(e))
    } finally {
      if (requestId.current === request) setBusy(false)
    }
  }

  const handleSyncAll = async () => {
    if (busy || !targetAccId) return
    const request = ++requestId.current
    setBusy(true)
    setError('')
    try {
      await syncGrokAccountBots(targetAccId, { includeDismissed: true })
      if (requestId.current !== request) return
      const first = useBotStore
        .getState()
        .bots.find((b) => b.platformId === 'grok' && b.accountIds.includes(targetAccId))
      onCreated(first?.id)
    } catch (e) {
      if (requestId.current === request) setError(errorMessage(e))
    } finally {
      if (requestId.current === request) setBusy(false)
    }
  }

  const existingCount = bots.filter(
    (b) => b.platformId === 'grok' && b.accountIds.includes(targetAccId)
  ).length

  const baseLabels = accounts.map((a) => (a.handle || a.displayName || '').trim())
  const labelCounts = new Map<string, number>()
  for (const lbl of baseLabels) {
    if (lbl) labelCounts.set(lbl.toLowerCase(), (labelCounts.get(lbl.toLowerCase()) ?? 0) + 1)
  }
  const formatAccountOption = (a: { id: string; displayName: string; handle: string }) => {
    const raw = (a.handle || a.displayName || '').trim()
    if (!raw) return a.id.slice(-6)
    const count = labelCounts.get(raw.toLowerCase()) ?? 0
    return count > 1 ? `${raw} (${a.id.slice(-4)})` : raw
  }
  const hasDuplicateHandle = [...labelCounts.values()].some((c) => c > 1)

  return (
    <div className="flex animate-veil-in flex-col gap-3.5 pt-1">
      <div className="rounded-xl border border-line bg-surface p-3.5">
        <div className="flex items-center justify-between gap-2">
          <div className="flex items-center gap-1.5">
            <span className="text-[13px] font-medium text-ink">{desktopCopy("在已登录账号下新建 Bot", "Create a bot in a signed-in account")}</span>
            {hasDuplicateHandle && (
              <span className="rounded bg-status-attention/15 px-1.5 py-0.5 text-[10.5px] font-medium text-status-attention-ink">{desktopCopy("重名账号已区分", "Duplicate account names were renamed.")}</span>
            )}
          </div>
          {accounts.length > 1 ? (
            <Select
              size="xs"
              variant="pill"
              value={targetAccId}
              disabled={busy}
              onValueChange={setTargetAccId}
              className="max-w-48"
              options={accounts.map((a) => ({
                value: a.id,
                label: formatAccountOption(a)
              }))}
            />
          ) : (
            <span className="truncate font-mono text-[11.5px] text-ink-muted">
              {accounts[0]?.handle || accounts[0]?.displayName}{desktopCopy("（已同步", " (synced: ")}{existingCount}{desktopCopy("个 Bot）", " bots)")}</span>
          )}
        </div>
        <div className="mt-2.5 flex gap-2">
          <input
            value={newName}
            onChange={(e) => setNewName(e.target.value)}
            placeholder={desktopCopy("输入新 Bot 名称…", "Enter a name for the new bot…")}
            className="h-9 min-w-0 flex-1 rounded-lg border border-line-strong bg-main px-3 text-[13px] text-ink outline-none focus:border-accent-600"
            onKeyDown={(e) => {
              if (e.key === 'Enter' && newName.trim()) {
                e.preventDefault()
                void handleCreateOnAccount()
              }
            }}
          />
          <Button
            variant="primary"
            size="sm"
            disabled={busy || !newName.trim()}
            onClick={() => void handleCreateOnAccount()}
          >
            <Plus className="size-3.5" />{desktopCopy(" 新建", " Create")}</Button>
        </div>
        <div className="mt-2 flex items-center justify-between pt-1">
          <button
            type="button"
            disabled={busy}
            onClick={() => void handleSyncAll()}
            className="inline-flex items-center gap-1 text-[12px] text-ink-secondary hover:text-ink"
          >
            <RefreshCw className={cn('size-3', busy && 'animate-spin')} />{desktopCopy("重新同步该账号下的全部 Bot 到左侧列表", "Resync all bots from this account to the sidebar")}</button>
        </div>
      </div>

      <button
        type="button"
        onClick={onLoginNewAccount}
        className="flex h-10 w-full items-center justify-between rounded-xl border border-dashed border-line px-3.5 text-[13px] text-ink-secondary transition-colors hover:border-ink/25 hover:bg-hover hover:text-ink"
      >
        <span>{desktopCopy("登录或导入另一个 Grok Bot 账号", "Sign in to another Grok account or import credentials")}</span>
        <ChevronRight className="size-4" />
      </button>

      {error && <p className="text-[12px] text-status-error">{desktopNotice(error)}</p>}
    </div>
  )
}

function moveFocus(event: KeyboardEvent<HTMLElement>) {
  if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return
  const buttons = [...event.currentTarget.querySelectorAll<HTMLButtonElement>('button:not(:disabled)')]
  const index = buttons.indexOf(document.activeElement as HTMLButtonElement)
  const next = buttons[(index + (event.key === 'ArrowDown' ? 1 : -1) + buttons.length) % buttons.length]
  if (next) {
    event.preventDefault()
    next.focus()
  }
}

function PlatformStep({
  listRef,
  initialPlatform,
  error,
  onPick,
  onBatch,
  onPreviewCodex,
  onCreateRoom
}: {
  listRef: RefObject<HTMLUListElement | null>
  initialPlatform?: PlatformId | null
  error?: string
  onPick: (platformId: PlatformId) => void
  onBatch: () => void
  onPreviewCodex?: () => void
  onCreateRoom: () => void
}) {
  useDesktopLocale()
  const platforms = adapterRegistry.listPlatforms().filter((p) => p.usable)
  const t = useT()
  const { primary, more } = splitAddAgentPlatforms(platforms)
  const renderPlatform = (p: (typeof platforms)[number]) => {
    const highlighted = initialPlatform === p.id
    return (
      <li key={p.id}>
        <button
          type="button"
          data-initial-platform={highlighted ? 'true' : undefined}
          onClick={() => onPick(p.id)}
          className={cn(
            'group press flex h-12 w-full items-center gap-3 rounded-xl px-2.5 text-left transition-colors duration-120 outline-none',
            highlighted
              ? 'bg-accent-50/70 ring-1 ring-accent-300/70 hover:bg-accent-50'
              : 'hover:bg-hover focus-visible:bg-hover focus-visible:ring-1 focus-visible:ring-line-strong active:bg-active'
          )}
        >
          <PlatformGlyph platform={p} size="md" />
          <span className="min-w-0 flex-1 truncate text-[14px] font-medium text-ink">
            {p.id === 'antigravity' ? 'Agy Cloud' : p.name}
          </span>
          <ChevronRight
            className={cn(
              'size-4 text-ink-muted transition-all duration-150 group-hover:translate-x-0.5 group-hover:opacity-100 group-focus-visible:opacity-100',
              highlighted ? 'opacity-100 text-accent-600' : 'opacity-0'
            )}
            aria-hidden
          />
        </button>
      </li>
    )
  }
  return (
    <div className="animate-veil-in">
      <ul ref={listRef} className="flex flex-col gap-0.5" onKeyDown={moveFocus} aria-label={t('Platforms')}>
        {onPreviewCodex && (
          <li>
            <button
              type="button"
              onClick={onPreviewCodex}
              className="press flex h-12 w-full items-center gap-3 rounded-xl px-2.5 text-left outline-none hover:bg-hover focus-visible:ring-1 focus-visible:ring-line-strong"
            >
              <span className="grid size-8 shrink-0 place-items-center rounded-lg bg-sunken">
                <Terminal className="size-4 text-ink" aria-hidden />
              </span>
              <span className="min-w-0 flex-1 truncate text-[14px] font-medium text-ink">{t('Local Codex')}</span>
              <span className="text-xs text-ink-muted">{t('Read-only preview')}</span>
              <ChevronRight className="size-4 text-ink-muted" aria-hidden />
            </button>
          </li>
        )}
        {onPreviewCodex && (
          <li aria-disabled="true" className="flex h-12 items-center gap-3 rounded-xl px-2.5 text-ink-muted">
            <PlatformGlyph platform={getPlatform('antigravity')} size="md" />
            <span className="min-w-0 flex-1 truncate text-[14px] font-medium">{t('Local Antigravity')}</span>
            <span className="text-xs">{t('Not connected yet')}</span>
          </li>
        )}
        {primary.map(renderPlatform)}
      </ul>
      {more.length > 0 && (
        <details className="mt-2 rounded-xl border border-line/70 px-2.5 py-1.5">
          <summary className="cursor-pointer text-[13px] font-medium text-ink-secondary">
            {t('More platforms')}
          </summary>
          <ul className="mt-1" aria-label={t('More platforms')} onKeyDown={moveFocus}>
            {more.map(renderPlatform)}
          </ul>
        </details>
      )}
      <div className="mt-3 grid grid-cols-2 gap-2">
        <button
          type="button"
          onClick={onCreateRoom}
          className="press flex h-10 items-center gap-2 rounded-xl border border-line/80 bg-sunken/40 px-3 text-left text-[12.5px] font-medium text-ink transition-colors outline-none hover:bg-hover focus-visible:ring-1 focus-visible:ring-line-strong"
        >
          <ArkRelayOrbSvg active className="size-4 shrink-0 text-ink" />
          <span className="truncate">{desktopCopy("多 Agent 协作室", "Multi-agent collaboration room")}</span>
        </button>
        <button
          type="button"
          onClick={onBatch}
          className="press flex h-10 items-center gap-2 rounded-xl border border-dashed border-line-strong px-3 text-left text-[12.5px] text-ink-secondary transition-colors outline-none hover:border-ink/20 hover:bg-hover hover:text-ink focus-visible:ring-1 focus-visible:ring-line-strong"
        >
          <ListPlus className="size-4 shrink-0" aria-hidden />
          <span className="truncate">{t('Batch import Muse accounts')}</span>
        </button>
      </div>
      {error && (
        <p className="mt-3 px-2 text-[12px] text-status-error" role="alert">
          {desktopNotice(error)}
        </p>
      )}
    </div>
  )
}

const SYSTEM_LOGIN_URLS: Partial<Record<PlatformId, string>> = {
  hark: 'https://app.hark.com/login',
  dot: 'https://chatgpt.com/dots',
  antigravity: 'https://antigravity.google.com/',
  'gemini-web': 'https://gemini.google.com/app',
  'meta-muse': 'https://muse.ai/',
  cue: 'https://cue.im/login'
}

/** Shared by the add-bot and add-account flows. */
export function LoginWaiting({
  platformId,
  accountId,
  windowClosed,
  onReopen,
  onImported
}: {
  platformId: PlatformId
  accountId?: string
  windowClosed: boolean
  onReopen: () => void
  /** Called after a paste-import verified the session for `accountId`. */
  onImported?: () => void
}) {
  useDesktopLocale()
  const platform = getPlatform(platformId)
  const actionRef = useRef<HTMLButtonElement>(null)
  const importInstructionsId = useId()
  const t = useT()
  const locale = usePrefsStore((s) => s.locale)
  const tr = (zh: string, en: string) => (locale === 'en' ? en : zh)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState('')
  const [rawInput, setRawInput] = useState('')
  const [refreshInput, setRefreshInput] = useState('')
  const [showRaw, setShowRaw] = useState(false)
  const [browserOpened, setBrowserOpened] = useState(false)
  const pasteAfterBrowserLogin =
    platformId === 'hark' || platformId === 'dot' || platformId === 'cue' || platformId === 'antigravity' || platformId === 'gemini-web'

  useEffect(() => actionRef.current?.focus(), [])

  const openGrokInSystemBrowser = async () => {
    if (!accountId || !window.electron?.grok?.openLogin) return
    setErr('')
    try {
      await window.electron.grok.openLogin({ accountId, openInBrowser: true })
      setBrowserOpened(true)
    } catch (e) {
      setErr(errorMessage(e))
    }
  }

  const systemLoginUrl = SYSTEM_LOGIN_URLS[platformId]
  const openPlatformInSystemBrowser = async () => {
    if (!systemLoginUrl) return
    setErr('')
    if (pasteAfterBrowserLogin) setShowRaw(true)
    const openHttps = window.electron?.muse?.openHttps
    if (!openHttps) {
      setErr(tr('当前环境暂不支持打开系统浏览器', 'System browser launch is unavailable here'))
      return
    }
    try {
      await openHttps(systemLoginUrl)
      setBrowserOpened(true)
    } catch (e) {
      setErr(errorMessage(e))
    }
  }

  const quickImportGrokRaw = async () => {
    if (!accountId || !rawInput.trim() || !window.electron?.grok?.setAccessToken) return
    setBusy(true)
    setErr('')
    try {
      const st = await window.electron.grok.setAccessToken({
        accountId,
        accessToken: rawInput.trim(),
        refreshToken: refreshInput.trim() || undefined
      })
      if (!st.signedIn) {
        setErr(desktopCopy("凭据无效，请检查粘贴的内容", "Invalid credentials. Check what you pasted and try again."))
      }
    } catch (e) {
      setErr(errorMessage(e))
    } finally {
      setBusy(false)
    }
  }

  const quickImportDotRaw = async () => {
    if (!accountId || (!rawInput.trim() && !refreshInput.trim()) || !window.electron?.dot?.importCredentials) return
    setBusy(true)
    setErr('')
    try {
      const st = await window.electron.dot.importCredentials({
        accountId,
        rawInput: rawInput.trim(),
        refreshToken: refreshInput.trim() || undefined
      })
      if (!st?.signedIn) {
        setErr(tr('未检测到有效 Dot 会话，请检查 Token / JSON', 'Invalid Dot credentials. Please check your Token or JSON.'))
        return
      }
      await window.electron.dot.cancelLogin?.(accountId).catch(() => undefined)
      onImported?.()
    } catch (e) {
      setErr(errorMessage(e))
    } finally {
      setBusy(false)
    }
  }

  const quickImportHarkRaw = async () => {
    if (!accountId || !rawInput.trim()) return
    setBusy(true)
    setErr('')
    try {
      await importHarkCredentialsForAccount(getBridge()?.hark, accountId, rawInput)
      onImported?.()
    } catch (e) {
      setErr(errorMessage(e))
    } finally {
      setBusy(false)
    }
  }

  const quickImportCueRaw = async () => {
    if (!accountId || !rawInput.trim() || !window.electron?.cue?.importCredentials) return
    setBusy(true)
    setErr('')
    try {
      const st = await window.electron.cue.importCredentials({
        accountId,
        credential: rawInput.trim(),
        verifyApiKey: true
      })
      if (!st.signedIn) {
        setErr(desktopCopy("未检测到有效 Cue 会话，请检查 Cookie（cue_session_id）/ Bearer Token", "No valid Cue session found. Check the session cookie or bearer token."))
        return
      }
      await window.electron.cue.cancelLogin?.(accountId).catch(() => undefined)
      onImported?.()
    } catch (e) {
      setErr(errorMessage(e))
    } finally {
      setBusy(false)
    }
  }

  const quickImportAntigravityRaw = async () => {
    if (!accountId || !rawInput.trim() || busy) return
    setBusy(true)
    setErr('')
    try {
      const status = await window.electron?.antigravity?.importCredentials?.({
        accountId,
        rawInput: rawInput.trim()
      })
      if (!status) {
        setErr(t('Antigravity credential import is unavailable here.'))
        return
      }
      if (!status.signedIn) {
        setErr(
          status.error?.trim() ||
            t('Could not verify your Antigravity session. Check the credentials and try again.')
        )
        return
      }
      // Antigravity's cancelLogin clears the account partition, including imported cookies.
      setRawInput('')
      onImported?.()
    } catch {
      setErr(t('Could not import your Antigravity credentials. Please try again.'))
    } finally {
      setBusy(false)
    }
  }

  const quickImportGeminiWebRaw = async () => {
    if (!accountId || !rawInput.trim() || busy) return
    setBusy(true)
    setErr('')
    try {
      const status = await window.electron?.geminiWeb?.importCredentials?.({
        accountId,
        rawInput: rawInput.trim()
      })
      if (!status) {
        setErr(t('Gemini Web credential import is unavailable here.'))
        return
      }
      if (!status.signedIn) {
        setErr(
          status.error?.trim() ||
            t('Could not verify your Gemini Web session. Check the credentials and try again.')
        )
        return
      }
      setRawInput('')
      onImported?.()
    } catch {
      setErr(t('Could not import your Gemini Web credentials. Please try again.'))
    } finally {
      setBusy(false)
    }
  }

  const waitingHeadline = browserOpened
    ? platformId === 'grok'
      ? tr('已在默认浏览器打开授权页，点击确认后将自动同步…', 'Authorization opened in your browser. Confirm there to sync automatically…')
      : pasteAfterBrowserLogin
        ? t('Opened in your system browser. After signing in, paste your credentials below.')
        : tr(
            '已在系统浏览器打开页面；如需完成账号安全验证或改用邮箱验证码，请在窗口内操作',
            'Opened in your system browser. Complete verification or use Email OTP in the sign-in window'
          )
    : windowClosed
      ? t('The sign-in window was closed')
      : t('Waiting for you to sign in…')

  return (
    <div className="flex animate-step-in flex-col items-center gap-4 pt-3 pb-2 text-center" role="status">
      <PlatformGlyph platform={platform} size="lg" />
      <p
        key={windowClosed ? 'closed' : browserOpened ? 'browser' : 'waiting'}
        className={cn(
          'animate-veil-in text-[14px] leading-5',
          windowClosed && !browserOpened ? 'text-ink' : 'shimmer-text'
        )}
      >
        {waitingHeadline}
      </p>

      <div className="flex flex-wrap justify-center gap-2">
        <Button
          ref={actionRef}
          variant={windowClosed && !browserOpened ? 'primary' : 'secondary'}
          disabled={busy}
          onClick={() => {
            setBrowserOpened(false)
            onReopen()
          }}
        >
          {windowClosed && !browserOpened ? t('Open again') : t('Show window')}
        </Button>

        {platformId === 'grok' && accountId && (
          <Button variant="secondary" disabled={busy} onClick={() => void openGrokInSystemBrowser()}>
            <ExternalLink className="size-3.5" />{desktopCopy("默认浏览器授权", "Sign in with your browser")}</Button>
        )}

        {systemLoginUrl && (
          <Button variant="secondary" disabled={busy} onClick={() => void openPlatformInSystemBrowser()}>
            <ExternalLink className="size-3.5" />
            {t('Open in system browser')}
          </Button>
        )}

        {(platformId === 'grok' || pasteAfterBrowserLogin) && accountId && (
          <Button variant="ghost" aria-expanded={showRaw} disabled={busy} onClick={() => setShowRaw((v) => !v)}>
            {t('Paste credentials')}
          </Button>
        )}
      </div>

      {platformId === 'grok' && showRaw && (
        <div className="flex w-full flex-col gap-1.5 text-left">
          <textarea
            value={rawInput}
            onChange={(e) => setRawInput(e.target.value)}
            placeholder={desktopCopy("粘贴 Access Token (eyJ...)、WorkosCursorSessionToken Cookie、JSON 或 API Key…", "Paste credentials…")}
            rows={3}
            spellCheck={false}
            className="w-full rounded-lg border border-line bg-surface p-2 font-mono text-[11.5px] text-ink outline-none focus:border-accent-600"
          />
          <input
            value={refreshInput}
            onChange={(e) => setRefreshInput(e.target.value)}
            placeholder={desktopCopy("可选：Refresh Token（用于自动续期）", "Optional refresh token")}
            className="h-8 w-full rounded-lg border border-line bg-surface px-2.5 font-mono text-[11.5px] text-ink outline-none focus:border-accent-600"
          />
          <Button
            size="sm"
            variant="primary"
            disabled={busy || !rawInput.trim()}
            onClick={() => void quickImportGrokRaw()}
          >
            {busy ? desktopCopy("正在验证并同步 Bot…", "Verifying and syncing bots…") : desktopCopy("导入并同步全部 Bot", "Import and sync all bots")}
          </Button>
        </div>
      )}

      {platformId === 'dot' && showRaw && (
        <div className="flex w-full flex-col gap-1.5 text-left">
          <textarea
            value={rawInput}
            onChange={(e) => setRawInput(e.target.value)}
            placeholder={desktopCopy("粘贴 ChatGPT access_token (eyJ...)、refresh_token (rt_...) 或 JSON…", "Paste a ChatGPT access token, refresh token, or JSON…")}
            rows={3}
            spellCheck={false}
            className="w-full rounded-lg border border-line bg-surface p-2 font-mono text-[11.5px] text-ink outline-none"
          />
          <input
            value={refreshInput}
            onChange={(e) => setRefreshInput(e.target.value)}
            placeholder={desktopCopy("可选：refresh_token (rt_...)", "Optional refresh token")}
            className="h-8 w-full rounded-lg border border-line bg-surface px-2.5 font-mono text-[11.5px] text-ink outline-none"
          />
          <Button
            size="sm"
            variant="primary"
            disabled={busy || (!rawInput.trim() && !refreshInput.trim())}
            onClick={() => void quickImportDotRaw()}
          >
            {busy ? desktopCopy("正在验证凭据…", "Verifying credentials…") : desktopCopy("导入凭据并继续", "Import credentials and continue")}
          </Button>
        </div>
      )}

      {platformId === 'hark' && showRaw && (
        <div className="flex w-full flex-col gap-1.5 text-left">
          <textarea
            value={rawInput}
            onChange={(e) => setRawInput(e.target.value)}
            placeholder={desktopCopy("粘贴 Hark Cookie（含 __Secure-hark.session_token=...）或 Session Token…", "Paste a Hark session cookie or token…")}
            rows={3}
            spellCheck={false}
            className="w-full rounded-lg border border-line bg-surface p-2 font-mono text-[11.5px] text-ink outline-none"
          />
          <Button
            size="sm"
            variant="primary"
            disabled={busy || !rawInput.trim()}
            onClick={() => void quickImportHarkRaw()}
          >
            {busy ? desktopCopy("正在验证会话…", "Verifying session…") : desktopCopy("导入凭据并继续", "Import credentials and continue")}
          </Button>
        </div>
      )}

      {platformId === 'cue' && showRaw && (
        <div className="flex w-full flex-col gap-1.5 text-left">
          <textarea
            value={rawInput}
            onChange={(e) => setRawInput(e.target.value)}
            placeholder={desktopCopy("粘贴 Manus API Key（sk-...）、Cue Cookie（cue_session_id=...）、Bearer Token (eyJ...) 或 JSON…", "Paste a Manus API key, Cue session cookie, bearer token, or JSON…")}
            rows={3}
            spellCheck={false}
            className="w-full rounded-lg border border-line bg-surface p-2 font-mono text-[11.5px] text-ink outline-none"
          />
          <Button
            size="sm"
            variant="primary"
            disabled={busy || !rawInput.trim()}
            onClick={() => void quickImportCueRaw()}
          >
            {busy ? desktopCopy("正在验证会话…", "Verifying session…") : desktopCopy("导入凭据并继续", "Import credentials and continue")}
          </Button>
        </div>
      )}

      {platformId === 'antigravity' && showRaw && (
        <div className="flex w-full flex-col gap-2 text-left">
          <p id={importInstructionsId} className="text-[12px] leading-relaxed text-ink-secondary">
            {t('Sign in to antigravity.google.com in Chrome or Edge. Open DevTools (F12 on Windows or ⌘⌥I on macOS) and go to Network. Select any request to antigravity.google.com or aicode.clients6.google.com, then choose Copy as cURL or copy its Cookie request header (copying document.cookie in Console is not enough because HttpOnly cookies such as SID are required). You can also export JSON from Cookie-Editor. Paste it below and select Connect & Continue.')}
          </p>
          <textarea
            value={rawInput}
            onChange={(event) => setRawInput(event.target.value)}
            aria-label={t('Antigravity credentials')}
            aria-describedby={importInstructionsId}
            placeholder={t('Paste a cURL command, Cookie header, or Cookie-Editor JSON')}
            rows={3}
            spellCheck={false}
            autoComplete="off"
            autoCapitalize="off"
            disabled={busy}
            className="w-full rounded-lg border border-line bg-surface p-2 font-mono text-[11.5px] text-ink outline-none focus:border-accent-600"
          />
          <Button
            size="sm"
            variant="primary"
            disabled={busy || !accountId || !rawInput.trim()}
            onClick={() => void quickImportAntigravityRaw()}
          >
            {busy ? t('Verifying session…') : t('Connect & Continue')}
          </Button>
        </div>
      )}

      {platformId === 'gemini-web' && showRaw && (
        <div className="flex w-full flex-col gap-2 text-left">
          <p id={importInstructionsId} className="text-[12px] leading-relaxed text-ink-secondary">
            {t('Sign in to gemini.google.com in Chrome or Edge. Open DevTools (F12 on Windows or ⌘⌥I on macOS) and go to Network. Select any request to gemini.google.com (such as batchexecute), then choose Copy as cURL or copy its Cookie request header (copying document.cookie in Console is not enough because HttpOnly cookies such as SID are required). You can also export JSON from Cookie-Editor. Paste it below and select Connect & Continue.')}
          </p>
          <textarea
            value={rawInput}
            onChange={(event) => setRawInput(event.target.value)}
            aria-label={t('Gemini Web credentials')}
            aria-describedby={importInstructionsId}
            placeholder={t('Paste a cURL command, Cookie header, or Cookie-Editor JSON')}
            rows={3}
            spellCheck={false}
            autoComplete="off"
            autoCapitalize="off"
            disabled={busy}
            className="w-full rounded-lg border border-line bg-surface p-2 font-mono text-[11.5px] text-ink outline-none focus:border-accent-600"
          />
          <Button
            size="sm"
            variant="primary"
            disabled={busy || !accountId || !rawInput.trim()}
            onClick={() => void quickImportGeminiWebRaw()}
          >
            {busy ? t('Verifying session…') : t('Connect & Continue')}
          </Button>
        </div>
      )}

      {err && <p role="alert" className="text-[12px] text-status-error">{desktopNotice(err)}</p>}
    </div>
  )
}

function NameStep({
  platformId,
  isCurrentWizard,
  template,
  onTemplate,
  defaultName,
  takenNames,
  onDone
}: {
  platformId: PlatformId
  isCurrentWizard: () => boolean
  template: BotTemplate
  onTemplate: (template: BotTemplate) => void
  defaultName: string
  takenNames: readonly string[]
  onDone: (name: string, avatar: string | undefined) => void
}) {
  useDesktopLocale()
  const [name, setName] = useState('')
  const [avatar, setAvatar] = useState<string | undefined>()
  const [decoding, setDecoding] = useState(false)
  const [error, setError] = useState('')
  const selectionId = useRef(0)
  const fileRef = useRef<HTMLInputElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const finalName = name.trim() || defaultName
  const t = useT()
  const locale = usePrefsStore((s) => s.locale)
  const tr = (zh: string, en: string) => (locale === 'en' ? en : zh)
  const isDuplicateName = takenNames.some(
    (existing) => existing.trim().toLowerCase() === finalName.toLowerCase()
  )
  const emoji = template.emoji

  useEffect(() => inputRef.current?.focus(), [])
  useLayoutEffect(() => () => {
    selectionId.current++
  }, [])

  const pickFile = async (file: File | undefined) => {
    if (!file) return
    const selection = ++selectionId.current
    const isCurrent = () => selectionId.current === selection && isCurrentWizard()
    setDecoding(true)
    setError('')
    try {
      const nextAvatar = await avatarFromFile(file)
      if (isCurrent()) setAvatar(nextAvatar)
    } catch (failure) {
      if (isCurrent()) setError(errorMessage(failure))
    } finally {
      if (isCurrent()) setDecoding(false)
    }
  }

  return (
    <form
      className="flex animate-step-in flex-col items-center gap-5 pt-2"
      onSubmit={(event) => {
        event.preventDefault()
        if (!decoding) onDone(finalName, avatar)
      }}
    >
      <div className="relative">
        <button
          type="button"
          onClick={() => fileRef.current?.click()}
          aria-label={avatar ? t('Change photo') : t('Add a photo')}
          title={avatar ? t('Change photo') : t('Add a photo')}
          className="group press-icon relative block rounded-full"
        >
          <span key={avatar ?? 'mark'} className="inline-flex animate-mark-pop">
            <BotAvatar emoji={emoji} seed={platformId} avatar={avatar} platformId={platformId} size="xl" />
          </span>
          <span className="absolute -right-1 -bottom-1 grid size-7 place-items-center rounded-full border-[0.5px] border-line-strong bg-main text-ink-secondary shadow-float transition-colors group-hover:text-ink">
            <Camera className="size-3.5" aria-hidden />
          </span>
        </button>
        <input
          ref={fileRef}
          type="file"
          accept="image/png,image/jpeg,image/webp,image/gif"
          hidden
          onChange={(event) => {
            const file = event.target.files?.[0]
            event.target.value = ''
            void pickFile(file)
          }}
        />
      </div>

      <div className="flex w-full flex-col gap-1.5">
        <input
          ref={inputRef}
          value={name}
          maxLength={NAME_MAX}
          onChange={(event) => setName(event.target.value)}
          placeholder={defaultName}
          aria-label={t('Bot name')}
          className="h-10 w-full rounded-lg border border-line-strong bg-surface px-3 text-center text-[14px] text-ink outline-none transition-[border-color,box-shadow] duration-100 placeholder:text-ink-muted focus:border-accent-600 focus:ring-3 focus:ring-accent-100"
        />
        {isDuplicateName && (
          <div className="flex items-center justify-center gap-2 text-[11.5px] text-status-attention-ink">
            <span>{tr('该名称已存在，群聊 @提及 时可能产生歧义', 'This bot name already exists and may conflict in @mentions')}</span>
            <button
              type="button"
              onClick={() => setName(freshName(finalName, takenNames))}
              className="font-medium text-accent-600 hover:underline"
            >
              {tr('自动区分', 'Auto-rename')}
            </button>
          </div>
        )}
        <TemplateStep selected={template.id} onPick={onTemplate} />
        {error && (
          <p className="text-center text-[12px] text-status-error" role="alert">
            {desktopNotice(error)}
          </p>
        )}
      </div>

      <div className="flex w-full items-center justify-end gap-2">
        {(avatar || decoding) && (
          <Button variant="ghost" className="mr-auto -ml-2" onClick={() => {
            selectionId.current++
            setDecoding(false)
            setError('')
            setAvatar(undefined)
          }}>
            {t('Remove photo')}
          </Button>
        )}
        <Button variant="primary" type="submit" disabled={decoding}>
          {t('Done')}
        </Button>
      </div>
    </form>
  )
}

function TemplateStep({ selected, onPick }: { selected: string; onPick: (template: BotTemplate) => void }) {
  const t = useT()
  const locale = usePrefsStore((s) => s.locale)
  return (
    <div className="mt-1 flex flex-col gap-1.5" role="radiogroup" aria-label={t('Starting style (optional)')}>
      <p className="px-0.5 text-left text-[12px] font-medium text-ink-muted">{t('Starting style (optional)')}</p>
      <ul className="grid grid-cols-2 gap-1.5">
        {BOT_TEMPLATES.map((raw) => {
          const tpl = localizeTemplate(raw, locale)
          const on = selected === raw.id
          return (
            <li key={raw.id}>
              <button
                type="button"
                role="radio"
                aria-checked={on}
                onClick={() => onPick(raw)}
                title={tpl.description}
                className={cn(
                  'press flex h-full w-full items-center gap-2 rounded-lg border px-2.5 py-2 text-left transition-colors',
                  on ? 'border-accent-600 bg-accent-50' : 'border-line bg-surface hover:border-line-strong hover:bg-hover'
                )}
              >
                <span className="text-[16px] leading-none" aria-hidden>
                  {raw.id === 'blank' ? '＋' : tpl.emoji}
                </span>
                <span className="min-w-0">
                  <span className="block truncate text-[12.5px] font-medium text-ink">
                    {raw.id === 'blank' ? t('None') : tpl.name}
                  </span>
                </span>
              </button>
            </li>
          )
        })}
      </ul>
    </div>
  )
}
