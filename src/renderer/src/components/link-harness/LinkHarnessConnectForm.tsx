import { useEffect, useState } from 'react'
import {
  LINK_HARNESS_DEFAULT_URL,
  type LinkHarnessConfig,
  type LinkHarnessConnector,
  type LinkHarnessProject,
  type LinkHarnessRuntime
} from '@shared/linkHarness'
import { Button } from '@/components/ui/Button'
import { Select } from '@/components/ui/Select'
import { getBridge } from '@/lib/bridge'

const fieldClass =
  'mt-1 w-full rounded-lg border border-line bg-surface px-3 py-2 text-sm text-ink placeholder:text-ink-muted focus:border-accent-500 focus:outline-none'

export interface LinkHarnessConnectResult {
  config: LinkHarnessConfig
  suggestedBotName: string
  handle: string
  displayName: string
}

export function LinkHarnessConnectForm({
  accountId,
  initial,
  onSaved
}: {
  accountId: string
  initial?: LinkHarnessConfig | null
  onSaved: (result: LinkHarnessConnectResult) => void | Promise<void>
}) {
  const [serverUrl, setServerUrl] = useState(initial?.serverUrl ?? LINK_HARNESS_DEFAULT_URL)
  const [authMode, setAuthMode] = useState<'password' | 'token'>('password')
  const [email, setEmail] = useState(initial?.email ?? '')
  const [password, setPassword] = useState('')
  const [accessToken, setAccessToken] = useState('')

  const [signedInConfig, setSignedInConfig] = useState<LinkHarnessConfig | null>(initial ?? null)
  const [connectors, setConnectors] = useState<LinkHarnessConnector[]>([])
  const [selectedConnectorId, setSelectedConnectorId] = useState(initial?.connectorId ?? '')
  const [runtimes, setRuntimes] = useState<LinkHarnessRuntime[]>([])
  const [selectedRuntimeKey, setSelectedRuntimeKey] = useState(
    initial?.runtimeId || initial?.runtimeType || ''
  )
  const [projects, setProjects] = useState<LinkHarnessProject[]>([])
  const [selectedProjectId, setSelectedProjectId] = useState(initial?.defaultProjectId ?? '')

  const [busy, setBusy] = useState(false)
  const [loadingRuntimes, setLoadingRuntimes] = useState(false)
  const [error, setError] = useState('')

  const loadConnectorsAndProjects = async () => {
    const api = getBridge()?.linkHarness
    if (!api) throw new Error('Link Harness 需要在桌面端应用中使用')
    const [conns, projs] = await Promise.all([
      api.listConnectors(accountId),
      api.listProjects(accountId).catch(() => [])
    ])
    setConnectors(conns)
    setProjects(projs)
    const preferred =
      conns.find((c) => c.id === selectedConnectorId) ??
      conns.find((c) => c.status === 'online') ??
      conns[0]
    if (preferred) {
      setSelectedConnectorId(preferred.id)
    }
  }

  useEffect(() => {
    if (!signedInConfig || !selectedConnectorId) return
    const api = getBridge()?.linkHarness
    if (!api) return
    let cancelled = false
    setLoadingRuntimes(true)
    void api
      .listRuntimes(accountId, selectedConnectorId)
      .then((list) => {
        if (cancelled) return
        const usable = list.filter((r) => r.present !== false && r.available !== false)
        const finalList = usable.length > 0 ? usable : list
        setRuntimes(finalList)
        const currentMatch = finalList.find(
          (r) => r.runtimeId === selectedRuntimeKey || r.runtimeType === selectedRuntimeKey
        )
        if (!currentMatch && finalList[0]) {
          setSelectedRuntimeKey(finalList[0].runtimeId || finalList[0].runtimeType)
        }
      })
      .catch((err) => {
        if (!cancelled) setError(err instanceof Error ? err.message : String(err))
      })
      .finally(() => {
        if (!cancelled) setLoadingRuntimes(false)
      })
    return () => {
      cancelled = true
    }
  }, [signedInConfig, selectedConnectorId, accountId])

  useEffect(() => {
    if (!initial) return
    void loadConnectorsAndProjects().catch(() => undefined)
  }, [])

  const handleLogin = async () => {
    setBusy(true)
    setError('')
    try {
      const api = getBridge()?.linkHarness
      if (!api) throw new Error('Link Harness 需要在桌面端应用中使用')
      const res = await api.login(accountId, {
        serverUrl: serverUrl.trim() || LINK_HARNESS_DEFAULT_URL,
        ...(authMode === 'token'
          ? { accessToken: accessToken.trim() }
          : { email: email.trim(), password })
      })
      if (!res.signedIn || !res.config) {
        throw new Error(res.error || '登录 Link Harness 失败')
      }
      setSignedInConfig(res.config)
      setPassword('')
      setAccessToken('')
      await loadConnectorsAndProjects()
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err))
    } finally {
      setBusy(false)
    }
  }

  const handleSaveTarget = async () => {
    setBusy(true)
    setError('')
    try {
      const api = getBridge()?.linkHarness
      if (!api) throw new Error('Link Harness 需要在桌面端应用中使用')
      const connector = connectors.find((c) => c.id === selectedConnectorId)
      const runtime = runtimes.find(
        (r) => r.runtimeId === selectedRuntimeKey || r.runtimeType === selectedRuntimeKey
      )
      const project = projects.find((p) => p.id === selectedProjectId)
      const connectorName = connector?.name || signedInConfig?.connectorName || 'PC'
      const runtimeType = runtime?.runtimeType || selectedRuntimeKey || 'codex'
      const runtimeName =
        runtime?.displayName || runtime?.typeDisplayName || runtime?.name || runtimeType

      const updated = await api.updateConfig(accountId, {
        connectorId: connector?.id,
        connectorName,
        runtimeType,
        runtimeId: runtime?.runtimeId,
        runtimeName,
        defaultProjectId: project?.id,
        defaultCwd: project?.cwd ?? undefined
      })

      const suggestedBotName = `${connectorName} · ${runtimeName}`.slice(0, 40)
      await onSaved({
        config: updated,
        suggestedBotName,
        handle: updated.email || updated.serverUrl,
        displayName: suggestedBotName
      })
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err))
    } finally {
      setBusy(false)
    }
  }

  const connectorProjects = projects.filter(
    (p) => !selectedConnectorId || p.connectorId === selectedConnectorId
  )

  return (
    <fieldset disabled={busy} className="space-y-3 py-2 text-sm text-ink-secondary">
      <label className="block">
        Link Harness 服务器地址
        <input
          className={fieldClass}
          type="url"
          value={serverUrl}
          placeholder={LINK_HARNESS_DEFAULT_URL}
          onChange={(e) => setServerUrl(e.target.value)}
        />
      </label>

      {!signedInConfig && (
        <>
          <div className="flex gap-2">
            <button
              type="button"
              onClick={() => setAuthMode('password')}
              className={`rounded-md px-2.5 py-1 text-xs font-medium ${
                authMode === 'password'
                  ? 'bg-accent-50 text-accent-700 ring-1 ring-accent-200'
                  : 'bg-sunken text-ink-muted hover:text-ink'
              }`}
            >
              邮箱 + 密码登录
            </button>
            <button
              type="button"
              onClick={() => setAuthMode('token')}
              className={`rounded-md px-2.5 py-1 text-xs font-medium ${
                authMode === 'token'
                  ? 'bg-accent-50 text-accent-700 ring-1 ring-accent-200'
                  : 'bg-sunken text-ink-muted hover:text-ink'
              }`}
            >
              Bearer Token
            </button>
          </div>

          {authMode === 'password' ? (
            <>
              <label className="block">
                邮箱
                <input
                  className={fieldClass}
                  type="email"
                  autoComplete="username"
                  value={email}
                  placeholder="you@example.com"
                  onChange={(e) => setEmail(e.target.value)}
                />
              </label>
              <label className="block">
                密码
                <input
                  className={fieldClass}
                  type="password"
                  autoComplete="current-password"
                  value={password}
                  placeholder="Link Harness 登录密码"
                  onChange={(e) => setPassword(e.target.value)}
                />
              </label>
            </>
          ) : (
            <label className="block">
              Access Token (JWT)
              <input
                className={fieldClass}
                type="password"
                autoComplete="off"
                spellCheck={false}
                value={accessToken}
                placeholder="粘贴 /api/v2 登录后的 Bearer Token"
                onChange={(e) => setAccessToken(e.target.value)}
              />
            </label>
          )}

          <Button
            variant="primary"
            size="sm"
            disabled={
              busy ||
              (authMode === 'password' ? !email.trim() || !password : !accessToken.trim())
            }
            onClick={() => void handleLogin()}
          >
            {busy ? '正在连接…' : '连接并拉取本机 Agent'}
          </Button>
        </>
      )}

      {signedInConfig && (
        <div className="space-y-3 rounded-lg border border-line bg-sunken/50 p-3">
          <div className="flex items-center justify-between text-xs">
            <span className="font-medium text-ink">
              已登录：{signedInConfig.displayName || signedInConfig.email || signedInConfig.serverUrl}
            </span>
            <button
              type="button"
              onClick={() => setSignedInConfig(null)}
              className="text-accent-600 hover:underline"
            >
              切换账号
            </button>
          </div>

          {connectors.length > 0 ? (
            <label className="block text-xs">
              选择电脑设备（Connector）
              <div className="mt-1">
                <Select
                  aria-label="选择电脑设备"
                  value={selectedConnectorId}
                  onValueChange={setSelectedConnectorId}
                  options={connectors.map((c) => ({
                    value: c.id,
                    label: `${c.name} (${c.status === 'online' ? '在线' : '离线'})`,
                    description: c.deviceOs || c.id
                  }))}
                />
              </div>
            </label>
          ) : (
            <p className="text-xs text-ink-muted">
              当前账号下还没有已绑定的电脑 Connector，请先在电脑上启动 Link Harness Connector。
            </p>
          )}

          {selectedConnectorId && (
            <label className="block text-xs">
              选择要接管的本地 Agent（Codex / Claude Code / Antigravity 等）
              <div className="mt-1">
                {loadingRuntimes ? (
                  <p className="py-1 text-xs text-ink-muted">正在检测本机运行时…</p>
                ) : runtimes.length > 0 ? (
                  <Select
                    aria-label="选择本地 Agent"
                    value={selectedRuntimeKey}
                    onValueChange={setSelectedRuntimeKey}
                    options={runtimes.map((r) => ({
                      value: r.runtimeId || r.runtimeType,
                      label: r.displayName || r.typeDisplayName || r.runtimeType,
                      description: `${r.runtimeType} · ${r.status}`
                    }))}
                  />
                ) : (
                  <p className="py-1 text-xs text-ink-muted">未检测到可用运行时，将默认使用 Codex。</p>
                )}
              </div>
            </label>
          )}

          {connectorProjects.length > 0 && (
            <label className="block text-xs">
              默认工作目录（新建会话时使用）
              <div className="mt-1">
                <Select
                  aria-label="默认工作目录"
                  value={selectedProjectId || connectorProjects[0]!.id}
                  onValueChange={setSelectedProjectId}
                  options={connectorProjects.map((p) => ({
                    value: p.id,
                    label: p.name,
                    description: p.cwd || p.id
                  }))}
                />
              </div>
            </label>
          )}

          <div className="flex items-center gap-2 pt-1">
            <Button
              variant="primary"
              size="sm"
              disabled={busy || !selectedConnectorId}
              onClick={() => void handleSaveTarget()}
            >
              {busy ? '正在保存…' : '保存并添加助手'}
            </Button>
            <Button
              size="sm"
              disabled={busy}
              onClick={() => void loadConnectorsAndProjects()}
            >
              刷新设备
            </Button>
          </div>
        </div>
      )}

      {error && (
        <p role="alert" className="text-xs text-status-error">
          {error}
        </p>
      )}
    </fieldset>
  )
}
