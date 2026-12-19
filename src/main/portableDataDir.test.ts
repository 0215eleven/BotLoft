import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { resolveCompatibleProfilePath, resolveUserDataDir, type UserDataDirContext } from './portableDataDir'

let root = ''
const readOnlyDirs: string[] = []

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'botloft-portable-'))
})

afterEach(() => {
  for (const dir of readOnlyDirs.splice(0)) {
    chmodSync(dir, 0o755)
  }
  rmSync(root, { recursive: true, force: true })
})

function makeReadOnly(dir: string): void {
  mkdirSync(dir, { recursive: true })
  readOnlyDirs.push(dir)
  chmodSync(dir, 0o555)
}

function makeContext(overrides: Partial<UserDataDirContext> = {}): UserDataDirContext {
  const appDataPath = join(root, 'appData')
  return {
    argv: [],
    env: {},
    platform: 'win32',
    execPath: join(root, 'extracted', 'BotLoft.exe'),
    exePath: join(root, 'bin', 'BotLoft.exe'),
    appDataPath,
    defaultUserDataPath: join(appDataPath, 'botloft'),
    ...overrides
  }
}

function seedLegacyBothub(appDataPath: string): string {
  const legacy = join(appDataPath, 'bothub')
  mkdirSync(join(legacy, 'Partitions'), { recursive: true })
  return legacy
}

describe('resolveUserDataDir', () => {
  it('creates BotLoftData under PORTABLE_EXECUTABLE_DIR on Windows', () => {
    const portableExeDir = join(root, 'PortableDrive')
    mkdirSync(portableExeDir)
    const ctx = makeContext({
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    })

    const result = resolveUserDataDir(ctx)

    expect(result).toEqual({
      source: 'portable',
      dir: join(portableExeDir, 'BotLoftData')
    })
    expect(readdirSync(join(portableExeDir, 'BotLoftData'))).toEqual([])
  })

  it('prefers PORTABLE_EXECUTABLE_DIR over a marker next to the extracted exe', () => {
    const portableExeDir = join(root, 'PortableDrive')
    const extractedDir = join(root, 'extracted')
    mkdirSync(portableExeDir)
    mkdirSync(extractedDir)
    writeFileSync(join(extractedDir, '.botloft-portable'), '')

    const result = resolveUserDataDir(makeContext({
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    }))

    expect(result.dir).toBe(join(portableExeDir, 'BotLoftData'))
  })

  it.each(['win32', 'linux'])('uses an existing BotLoftData folder next to the executable on %s', (platform) => {
    const exeDir = join(root, 'bin')
    const dataDir = join(exeDir, 'BotLoftData')
    mkdirSync(dataDir, { recursive: true })

    const result = resolveUserDataDir(makeContext({ platform }))

    expect(result).toEqual({ source: 'portable', dir: dataDir })
  })

  it('creates BotLoftData next to the executable when a .botloft-portable marker exists', () => {
    const exeDir = join(root, 'bin')
    mkdirSync(exeDir)
    writeFileSync(join(exeDir, '.botloft-portable'), '')

    const result = resolveUserDataDir(makeContext())

    expect(result).toEqual({ source: 'portable', dir: join(exeDir, 'BotLoftData') })
    expect(existsSync(join(exeDir, 'BotLoftData'))).toBe(true)
  })

  it('stays on default userData when no marker or BotLoftData folder exists next to the executable', () => {
    const ctx = makeContext()
    mkdirSync(join(root, 'bin'))

    expect(resolveUserDataDir(ctx)).toEqual({
      source: 'default',
      dir: ctx.defaultUserDataPath
    })
  })

  it('detects a sibling BotLoftData folder next to BotLoft.app on macOS', () => {
    const dataDir = join(root, 'BotLoftData')
    const execPath = join(root, 'BotLoft.app', 'Contents', 'MacOS', 'BotLoft')
    mkdirSync(dataDir)

    const result = resolveUserDataDir(makeContext({ platform: 'darwin', execPath }))

    expect(result).toEqual({ source: 'portable', dir: dataDir })
  })

  it('creates BotLoftData next to BotLoft.app on macOS when .botloft-portable exists', () => {
    const execPath = join(root, 'BotLoft.app', 'Contents', 'MacOS', 'BotLoft')
    mkdirSync(join(root, 'BotLoft.app', 'Contents', 'MacOS'), { recursive: true })
    writeFileSync(join(root, '.botloft-portable'), '')

    const result = resolveUserDataDir(makeContext({ platform: 'darwin', execPath }))

    expect(result).toEqual({ source: 'portable', dir: join(root, 'BotLoftData') })
    expect(existsSync(join(root, 'BotLoftData'))).toBe(true)
  })

  it('ignores markers inside the macOS bundle or outside a .app bundle', () => {
    const appMacos = join(root, 'BotLoft.app', 'Contents', 'MacOS')
    mkdirSync(appMacos, { recursive: true })
    writeFileSync(join(appMacos, '.botloft-portable'), '')

    expect(resolveUserDataDir(makeContext({ platform: 'darwin', execPath: join(appMacos, 'BotLoft') })).source)
      .toBe('default')

    const bareDir = join(root, 'bare')
    mkdirSync(bareDir)
    writeFileSync(join(bareDir, '.botloft-portable'), '')
    expect(resolveUserDataDir(makeContext({ platform: 'darwin', execPath: join(bareDir, 'BotLoft') })).source)
      .toBe('default')
  })

  it('lets an explicit --user-data-dir CLI arg win over portable mode and legacy migration', () => {
    const portableExeDir = join(root, 'PortableDrive')
    const cliDir = join(root, 'CliData')
    const exeDir = join(root, 'bin')
    mkdirSync(portableExeDir)
    mkdirSync(exeDir)
    writeFileSync(join(exeDir, '.botloft-portable'), '')
    seedLegacyBothub(join(root, 'appData'))

    const equalsArg = resolveUserDataDir(makeContext({
      argv: ['BotLoft.exe', `--user-data-dir=${cliDir}`, '--open-grok-login'],
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    }))
    expect(equalsArg).toEqual({ source: 'cli', dir: cliDir })

    const spacedArg = resolveUserDataDir(makeContext({
      argv: ['BotLoft.exe', '--user-data-dir', cliDir],
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    }))
    expect(spacedArg).toEqual({ source: 'cli', dir: cliDir })
  })

  it('uses the last non-empty --user-data-dir and ignores empty values', () => {
    const portableExeDir = join(root, 'PortableDrive')
    mkdirSync(portableExeDir)

    const repeated = resolveUserDataDir(makeContext({
      argv: ['BotLoft.exe', '--user-data-dir=first', '--user-data-dir=second']
    }))
    expect(repeated).toEqual({ source: 'cli', dir: join(process.cwd(), 'second') })

    const empty = resolveUserDataDir(makeContext({
      argv: ['BotLoft.exe', '--user-data-dir=', '--user-data-dir', '--open-grok-login'],
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    }))
    expect(empty).toEqual({ source: 'portable', dir: join(portableExeDir, 'BotLoftData') })
  })

  it('takes precedence over the legacy bothub migration', () => {
    const ctx = makeContext()
    const legacy = seedLegacyBothub(ctx.appDataPath)
    const portableExeDir = join(root, 'PortableDrive')
    mkdirSync(portableExeDir)

    const result = resolveUserDataDir({
      ...ctx,
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    })

    expect(legacy).not.toBe(result.dir)
    expect(result).toEqual({ source: 'portable', dir: join(portableExeDir, 'BotLoftData') })
  })

  it('takes precedence over legacy bothub migration on macOS via a sibling marker', () => {
    const execPath = join(root, 'BotLoft.app', 'Contents', 'MacOS', 'BotLoft')
    const ctx = makeContext({ platform: 'darwin', execPath })
    seedLegacyBothub(ctx.appDataPath)
    mkdirSync(join(root, 'BotLoft.app', 'Contents', 'MacOS'), { recursive: true })
    writeFileSync(join(root, '.botloft-portable'), '')

    const result = resolveUserDataDir(ctx)

    expect(result).toEqual({ source: 'portable', dir: join(root, 'BotLoftData') })
  })

  // Windows ignores chmod read-only bits on directories, so permission-denied
  // directory fixtures only apply on POSIX. Windows fallback is covered below.
  it.skipIf(process.platform === 'win32')('falls back to default userData with a warning when the portable parent is read-only', () => {
    const portableExeDir = join(root, 'ReadOnlyDmg')
    makeReadOnly(portableExeDir)

    const result = resolveUserDataDir(makeContext({
      env: { PORTABLE_EXECUTABLE_DIR: portableExeDir }
    }))

    expect(result.source).toBe('fallback')
    expect(result.dir).toBe(join(root, 'appData', 'botloft'))
    expect(result.warning).toContain(join(portableExeDir, 'BotLoftData'))
    expect(existsSync(join(portableExeDir, 'BotLoftData'))).toBe(false)
  })

  it.skipIf(process.platform === 'win32')('falls back to default userData with a warning when an existing BotLoftData folder is read-only', () => {
    const exeDir = join(root, 'bin')
    const dataDir = join(exeDir, 'BotLoftData')
    makeReadOnly(dataDir)

    const result = resolveUserDataDir(makeContext())

    expect(result.source).toBe('fallback')
    expect(result.dir).toBe(join(root, 'appData', 'botloft'))
    expect(result.warning).toContain(dataDir)
  })

  it('falls back to default userData when PORTABLE_EXECUTABLE_DIR is a regular file', () => {
    const portableExeFile = join(root, 'NotADirectory')
    writeFileSync(portableExeFile, 'file')

    const result = resolveUserDataDir(makeContext({
      env: { PORTABLE_EXECUTABLE_DIR: portableExeFile }
    }))

    expect(result.source).toBe('fallback')
    expect(result.dir).toBe(join(root, 'appData', 'botloft'))
    expect(result.warning).toBeDefined()
  })

  it('falls back without throwing when BotLoftData is a regular file', () => {
    const exeDir = join(root, 'bin')
    mkdirSync(exeDir)
    writeFileSync(join(exeDir, '.botloft-portable'), '')
    writeFileSync(join(exeDir, 'BotLoftData'), 'not a directory')

    const result = resolveUserDataDir(makeContext())

    expect(result.source).toBe('fallback')
    expect(result.dir).toBe(join(root, 'appData', 'botloft'))
    expect(result.warning).toBeDefined()
  })

  it('skips legacy bothub migration when portable mode falls back to default userData', () => {
    const portableExeFile = join(root, 'NotADirectory')
    writeFileSync(portableExeFile, 'file')
    const ctx = makeContext({ env: { PORTABLE_EXECUTABLE_DIR: portableExeFile } })
    const legacy = seedLegacyBothub(ctx.appDataPath)

    const result = resolveUserDataDir(ctx)

    expect(result.dir).toBe(ctx.defaultUserDataPath)
    expect(result.dir).not.toBe(legacy)
    expect(result.source).toBe('fallback')
  })

  it('keeps the legacy bothub migration when portable mode is not active', () => {
    const ctx = makeContext()
    const legacy = seedLegacyBothub(ctx.appDataPath)

    expect(resolveUserDataDir(ctx)).toEqual({ source: 'legacy', dir: legacy })

    mkdirSync(join(ctx.appDataPath, 'botloft', 'Partitions'), { recursive: true })
    expect(resolveUserDataDir(ctx)).toEqual({ source: 'default', dir: ctx.defaultUserDataPath })
  })

  it('leaves no write-probe files behind in a writable portable directory', () => {
    const portableExeDir = join(root, 'PortableDrive')
    mkdirSync(portableExeDir)

    resolveUserDataDir(makeContext({ env: { PORTABLE_EXECUTABLE_DIR: portableExeDir } }))

    expect(readdirSync(join(portableExeDir, 'BotLoftData'))).toEqual([])
  })
})

describe('BotLoft profile continuity', () => {
  it('reuses existing portable data with or without the Windows launcher', () => {
    const dir = join(root, 'bin')
    const previous = join(dir, 'BotArkData')
    mkdirSync(previous, { recursive: true })
    writeFileSync(join(dir, '.botloft-portable'), '')
    for (const env of [{}, { PORTABLE_EXECUTABLE_DIR: dir }]) {
      expect(resolveUserDataDir(makeContext({ env }))).toEqual({ source: 'portable', dir: previous })
    }
    expect(existsSync(join(dir, 'BotLoftData'))).toBe(false)
  })

  it('recognizes an older portable marker on a fresh drive', () => {
    const dir = join(root, 'bin')
    mkdirSync(dir)
    writeFileSync(join(dir, '.botark-portable'), '')
    expect(resolveUserDataDir(makeContext())).toEqual({ source: 'portable', dir: join(dir, 'BotLoftData') })
  })

  it('keeps the old packaged profile when the displayed product name changes', () => {
    const appData = join(root, 'appData')
    const previous = join(appData, 'BotArk')
    mkdirSync(previous, { recursive: true })
    expect(resolveCompatibleProfilePath(appData, true)).toBe(previous)
  })

  it('reuses existing BoxLoft packaged and portable profiles', () => {
    const appData = join(root, 'appData')
    const boxLoft = join(appData, 'BoxLoft')
    mkdirSync(boxLoft, { recursive: true })
    expect(resolveCompatibleProfilePath(appData, true)).toBe(boxLoft)

    const dir = join(root, 'bin')
    const boxLoftPortable = join(dir, 'BoxLoftData')
    mkdirSync(boxLoftPortable, { recursive: true })
    expect(resolveUserDataDir(makeContext())).toEqual({ source: 'portable', dir: boxLoftPortable })
  })

  it('uses the [botloft] prefix in portable fallback warnings', () => {
    const portableExeFile = join(root, 'NotADirectory')
    writeFileSync(portableExeFile, 'file')
    const result = resolveUserDataDir(makeContext({ env: { PORTABLE_EXECUTABLE_DIR: portableExeFile } }))
    expect(result.source).toBe('fallback')
    expect(result.warning).toMatch(/^\[botloft\]/)
  })

  it('recognizes prior lowercase profiles on case-sensitive filesystems', () => {
    const appData = join(root, 'appData')
    const previous = join(appData, 'botark')
    mkdirSync(previous, { recursive: true })
    expect(resolveCompatibleProfilePath(appData, false)).toBe(previous)
    expect(resolveCompatibleProfilePath(appData, true).toLowerCase()).toBe(previous.toLowerCase())
  })

  it('uses the new name for fresh development and packaged profiles', () => {
    const appData = join(root, 'appData')
    expect(resolveCompatibleProfilePath(appData, false)).toBe(join(appData, 'botloft'))
    expect(resolveCompatibleProfilePath(appData, true)).toBe(join(appData, 'BotLoft'))
  })
})
