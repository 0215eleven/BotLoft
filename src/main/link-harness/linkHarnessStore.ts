/**
 * Encrypted credential & target-runtime store for Link Harness accounts.
 *
 * Persists per-account `{ serverUrl, accessToken, userId, email, displayName,
 * connectorId, runtimeType, runtimeId, defaultProjectId, defaultCwd }` inside
 * BotLoft's hardware-backed `bothub-vault.json` (`internal.link-harness.<id>`),
 * so access tokens never leave the Electron main process.
 */
import { createMutex } from '@shared/proxyPool'
import type { LinkHarnessConfig } from '@shared/linkHarness'
import { deleteVaultSecret, getVaultSecret, listVaultKeys, setVaultSecret } from '../securityVault'
import { normalizeLinkHarnessServerUrl } from './linkHarnessProtocol'

const VAULT_PREFIX = 'internal.link-harness.'
const withStoreLock = createMutex()

export interface LinkHarnessCredentials extends LinkHarnessConfig {
  accessToken: string
}

function vaultKey(accountId: string): string {
  if (typeof accountId !== 'string' || !/^[\w-]{1,100}$/.test(accountId)) {
    throw new Error('Invalid Link Harness account ID')
  }
  return `${VAULT_PREFIX}${accountId}`
}

export function listLinkHarnessAccounts(): string[] {
  return listVaultKeys(VAULT_PREFIX).map((key) => key.slice(VAULT_PREFIX.length))
}

export async function readLinkHarnessCredentials(
  accountId: string
): Promise<LinkHarnessCredentials | null> {
  const key = vaultKey(accountId)
  const raw = await getVaultSecret(key)
  if (!raw) {
    if (listVaultKeys(key).includes(key)) {
      throw new Error('无法解密 Link Harness 凭据')
    }
    return null
  }
  const parsed = JSON.parse(raw) as Partial<LinkHarnessCredentials>
  if (!parsed.accessToken || !parsed.serverUrl) return null
  return {
    ...parsed,
    serverUrl: normalizeLinkHarnessServerUrl(parsed.serverUrl),
    accessToken: parsed.accessToken
  }
}

export function publicLinkHarnessConfig(creds: LinkHarnessCredentials): LinkHarnessConfig {
  const { accessToken: _secret, ...pub } = creds
  return pub
}

export function saveLinkHarnessCredentials(
  accountId: string,
  creds: LinkHarnessCredentials
): Promise<LinkHarnessConfig> {
  return withStoreLock(async () => {
    const normalized: LinkHarnessCredentials = {
      ...creds,
      serverUrl: normalizeLinkHarnessServerUrl(creds.serverUrl),
      accessToken: creds.accessToken.trim()
    }
    if (!normalized.accessToken) {
      throw new Error('Link Harness 访问令牌不能为空')
    }
    await setVaultSecret(vaultKey(accountId), JSON.stringify(normalized))
    return publicLinkHarnessConfig(normalized)
  })
}

export function updateLinkHarnessConfig(
  accountId: string,
  patch: Partial<Omit<LinkHarnessConfig, 'serverUrl'>> & { serverUrl?: string }
): Promise<LinkHarnessConfig> {
  return withStoreLock(async () => {
    const existing = await readLinkHarnessCredentials(accountId)
    if (!existing) {
      throw new Error('Link Harness 账号尚未登录')
    }
    const next: LinkHarnessCredentials = {
      ...existing,
      ...patch,
      serverUrl: patch.serverUrl ? normalizeLinkHarnessServerUrl(patch.serverUrl) : existing.serverUrl
    }
    await setVaultSecret(vaultKey(accountId), JSON.stringify(next))
    return publicLinkHarnessConfig(next)
  })
}

export function clearLinkHarnessCredentials(accountId: string): Promise<{ signedIn: false }> {
  return withStoreLock(async () => {
    const keys = accountId === '*' ? listVaultKeys(VAULT_PREFIX) : [vaultKey(accountId)]
    for (const key of keys) {
      await deleteVaultSecret(key)
    }
    return { signedIn: false as const }
  })
}
