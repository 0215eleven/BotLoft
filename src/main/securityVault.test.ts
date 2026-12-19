import { chmodSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { VAULT_CHANNELS } from '@shared/ipc'

const dir = mkdtempSync(join(tmpdir(), 'bothub-vault-'))
let encryptionAvailable = true
let useFixedKey = false

const encrypt = vi.fn(async (plain: string): Promise<Buffer> => Buffer.from(`enc:${plain}`, 'utf8'))
const handlers = new Map<string, (event: unknown, ...args: unknown[]) => unknown>()

vi.mock('electron', () => ({
  app: {
    getPath: () => dir,
    isPackaged: false
  },
  ipcMain: {
    handle: (channel: string, handler: (event: unknown, ...args: unknown[]) => unknown) => handlers.set(channel, handler)
  },
  safeStorage: {
    isEncryptionAvailable: () => encryptionAvailable,
    isAsyncEncryptionAvailable: async () => encryptionAvailable,
    getSelectedStorageBackend: () => useFixedKey ? 'basic_text' : 'gnome_libsecret',
    encryptStringAsync: encrypt,
    decryptStringAsync: async (buf: Buffer) => {
      const str = buf.toString('utf8')
      if (!str.startsWith('enc:')) throw new Error('corrupt ciphertext')
      return { result: str.slice(4), shouldReEncrypt: false }
    }
  },
  session: {
    fromPartition: () => ({ setProxy: vi.fn(async () => undefined) })
  }
}))

vi.mock('./webContentsViewManager', () => ({
  partitionForAccount: (id: string) => `persist:bothub-account-${id}`
}))

const {
  AUDITED_STORES,
  clearAllVaultSecrets,
  deleteVaultSecret,
  getSecurityVaultStatus,
  getVaultSecret,
  hardenVaultFilePermissions,
  listHardenedVaultFileNames,
  registerVaultIpc,
  setVaultSecret
} = await import('./securityVault')
registerVaultIpc()

afterAll(() => rmSync(dir, { recursive: true, force: true }))

beforeEach(async () => {
  encryptionAvailable = true
  useFixedKey = false
  encrypt.mockClear()
  await clearAllVaultSecrets()
})

describe('securityVault', () => {
  it('encrypts secrets via safeStorage with 0600 permissions and never writes plaintext', async () => {
    const secret = 'sensitive-dot-memory-snapshot-markdown'
    const res = await setVaultSecret('dot.memory.draft', secret)
    expect(res.ok).toBe(true)
    expect(res.encrypted).toBe(true)

    const diskRaw = readFileSync(join(dir, 'bothub-vault.json'), 'utf8')
    expect(diskRaw).not.toContain(secret)

    if (process.platform !== 'win32') {
      const mode = statSync(join(dir, 'bothub-vault.json')).mode & 0o777
      expect(mode).toBe(0o600)
    }

    await expect(getVaultSecret('dot.memory.draft')).resolves.toBe(secret)
    await deleteVaultSecret('dot.memory.draft')
    await expect(getVaultSecret('dot.memory.draft')).resolves.toBeNull()
  })

  it('fails closed when safeStorage is unavailable', async () => {
    encryptionAvailable = false
    await expect(setVaultSecret('dot.memory.draft', 'secret')).rejects.toThrow(/safeStorage/)
  })

  it('reports the Linux fixed-key fallback as unavailable and refuses to store secrets with it', async () => {
    const path = join(dir, 'bothub-vault.json')
    writeFileSync(path, JSON.stringify({ 'legacy.secret': { enc: Buffer.from('enc:saved').toString('base64'), updatedAtMs: 1 } }))
    useFixedKey = true
    expect((await getSecurityVaultStatus()).keychainAvailable).toBe(false)
    await expect(setVaultSecret('dot.memory.draft', 'secret')).rejects.toThrow(/safeStorage/)
    expect(encrypt).not.toHaveBeenCalled()
    await expect(getVaultSecret('legacy.secret')).resolves.toBe('saved')
  })

  it('clears only public keys through renderer IPC', async () => {
    await setVaultSecret('internal.slack.tokens', 'private')
    await setVaultSecret('dot.memory.draft', 'public')

    await expect(handlers.get(VAULT_CHANNELS.clearAll)!(undefined)).resolves.toEqual({ ok: true })
    await expect(getVaultSecret('dot.memory.draft')).resolves.toBeNull()
    await expect(getVaultSecret('internal.slack.tokens')).resolves.toBe('private')
    await expect(handlers.get(VAULT_CHANNELS.deleteSecret)!(undefined, ' internal.slack.tokens ')).rejects.toThrow('Private vault key')

    await clearAllVaultSecrets()
    await expect(getVaultSecret('internal.slack.tokens')).resolves.toBeNull()
  })

  it('serializes set, delete and clear before starting asynchronous encryption', async () => {
    let resolveFirst!: (value: Buffer) => void
    const first = new Promise<Buffer>((resolve) => { resolveFirst = resolve })
    encrypt.mockImplementationOnce(() => first)
    const set = setVaultSecret('pending.secret', 'first')
    const del = deleteVaultSecret('pending.secret')
    const clear = handlers.get(VAULT_CHANNELS.clearAll)!(undefined)
    const replace = setVaultSecret('pending.secret', 'latest')
    try {
      await vi.waitFor(() => expect(encrypt).toHaveBeenCalledWith('first'))
      expect(encrypt).toHaveBeenCalledTimes(1)
    } finally {
      resolveFirst(Buffer.from('enc:first'))
      await Promise.all([set, del, clear, replace])
    }
    await expect(getVaultSecret('pending.secret')).resolves.toBe('latest')
  })

  it('rejects unsafe vault keys', async () => {
    await expect(setVaultSecret('../escape', 'x')).rejects.toBeInstanceOf(TypeError)
  })

  it('audits and repairs loose file permissions to 0600', async () => {
    const looseFile = join(dir, 'dot-accounts.json')
    writeFileSync(looseFile, JSON.stringify({ acc_1: { encTokens: 'abc' } }), { mode: 0o644 })
    if (process.platform !== 'win32') {
      chmodSync(looseFile, 0o644)
      const before = await getSecurityVaultStatus({ accountId: 'acc_1', platformId: 'dot' })
      const dotStore = before.stores.find((s) => s.id === 'dot-tokens')
      expect(dotStore?.ownerOnly).toBe(false)

      const repaired = hardenVaultFilePermissions()
      expect(repaired).toBeGreaterThanOrEqual(1)

      const after = await getSecurityVaultStatus({ accountId: 'acc_1', platformId: 'dot' })
      expect(after.stores.find((s) => s.id === 'dot-tokens')?.ownerOnly).toBe(true)
      expect(after.accountAudit?.partition).toBe('persist:bothub-account-acc_1')
      expect(after.accountAudit?.failClosedGuard).toBe(true)
    }
  })

  it('audits Orca, Gemini SQLite, Dispatch MCP (with legacy fallback), Slack rooms, and device ID files', async () => {
    const hardened = new Set(listHardenedVaultFileNames())
    for (const expected of [
      'orca-accounts.json',
      'gemini-sessions.sqlite',
      'gemini-sessions.sqlite-wal',
      'gemini-sessions.sqlite-shm',
      'botloft-dispatch-mcp.json',
      'botark-dispatch-mcp.json',
      'slack-rooms.json',
      'grok-machine-ids.json',
      'cue-device-ids.json',
      'muse-native-devices.json'
    ]) {
      expect(hardened.has(expected)).toBe(true)
    }
    expect(AUDITED_STORES.map((s) => s.id)).toEqual(expect.arrayContaining([
      'orca-accounts',
      'gemini-sessions',
      'dispatch-mcp',
      'slack-rooms'
    ]))

    const orcaFile = join(dir, 'orca-accounts.json')
    const geminiDb = join(dir, 'gemini-sessions.sqlite')
    const legacyDispatch = join(dir, 'botark-dispatch-mcp.json')
    const slackFile = join(dir, 'slack-rooms.json')
    writeFileSync(orcaFile, JSON.stringify({ acc_orca: { botName: 'helper', updatedAtMs: 1 } }), { mode: 0o644 })
    writeFileSync(geminiDb, Buffer.from('SQLite format 3\0binary-payload'), { mode: 0o644 })
    writeFileSync(legacyDispatch, JSON.stringify({ tokenSha256: 'a'.repeat(64), allowedTargets: [], confirmEachTask: true }), { mode: 0o644 })
    writeFileSync(slackFile, JSON.stringify({ teamId: 'T1', bindings: [] }), { mode: 0o644 })

    try {
      const status = await getSecurityVaultStatus({ accountId: 'acc_gw', platformId: 'gemini-web' })
      expect(status.accountAudit?.transportProtocol).toContain('StreamGenerate')
      expect(status.stores.find((s) => s.id === 'orca-accounts')).toMatchObject({ exists: true, entryCount: 1 })
      expect(status.stores.find((s) => s.id === 'gemini-sessions')).toMatchObject({ exists: true, entryCount: 0 })
      expect(status.stores.find((s) => s.id === 'dispatch-mcp')).toMatchObject({
        exists: true,
        fileName: 'botark-dispatch-mcp.json'
      })
      expect(status.stores.find((s) => s.id === 'slack-rooms')).toMatchObject({ exists: true })

      if (process.platform !== 'win32') {
        for (const f of [orcaFile, geminiDb, legacyDispatch, slackFile]) chmodSync(f, 0o644)
        expect(hardenVaultFilePermissions()).toBeGreaterThanOrEqual(4)
        for (const f of [orcaFile, geminiDb, legacyDispatch, slackFile]) {
          expect(statSync(f).mode & 0o777).toBe(0o600)
        }
      }
    } finally {
      for (const f of [orcaFile, geminiDb, legacyDispatch, slackFile]) {
        rmSync(f, { force: true })
      }
    }
  })
})
