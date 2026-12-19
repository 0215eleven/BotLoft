import { closeSync, existsSync, mkdirSync, openSync, statSync, unlinkSync } from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'

const CLI_FLAG = '--user-data-dir'
const PORTABLE_DATA_DIRNAME = 'BotLoftData'
const PORTABLE_MARKER = '.botloft-portable'
const LEGACY_PORTABLE_DATA_DIRNAMES = ['BoxLoftData', 'BotArkData'] as const
const LEGACY_PORTABLE_MARKERS = ['.boxloft-portable', '.botark-portable'] as const

export interface UserDataDirContext {
  argv: readonly string[]
  env: Readonly<Record<string, string | undefined>>
  platform: string
  execPath: string
  exePath: string
  appDataPath: string
  defaultUserDataPath: string
}

export type UserDataDirResolution =
  | { source: 'cli' | 'portable' | 'legacy' | 'default'; dir: string; warning?: undefined }
  | { source: 'fallback'; dir: string; warning: string }

function unquote(value: string): string {
  const trimmed = value.trim()
  const first = trimmed[0]
  if (trimmed.length >= 2 && (first === '"' || first === "'") && trimmed.endsWith(first)) {
    return trimmed.slice(1, -1).trim()
  }
  return trimmed
}

function findCliUserDataDir(argv: readonly string[]): string | null {
  let found: string | null = null
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]!
    if (arg.startsWith(`${CLI_FLAG}=`)) {
      const value = unquote(arg.slice(CLI_FLAG.length + 1))
      if (value) found = value
    } else if (arg === CLI_FLAG) {
      const next = argv[i + 1]
      if (next && !next.startsWith('--')) {
        const value = unquote(next)
        if (value) found = value
        i++
      }
    }
  }
  return found ? resolve(found) : null
}

function isDirectory(path: string): boolean {
  try {
    return statSync(path).isDirectory()
  } catch {
    return false
  }
}

function macAppParentDir(execPath: string): string | null {
  const macosDir = dirname(execPath)
  if (basename(macosDir) !== 'MacOS') return null
  const contentsDir = dirname(macosDir)
  if (basename(contentsDir) !== 'Contents') return null
  const bundleDir = dirname(contentsDir)
  const bundleName = basename(bundleDir)
  if (!bundleName.endsWith('.app') || bundleName.length <= '.app'.length) return null
  return dirname(bundleDir)
}

function findPortableCandidate(context: UserDataDirContext): string | null {
  // electron-builder's Windows portable launcher unpacks into %TEMP% and sets
  // PORTABLE_EXECUTABLE_DIR to the folder that holds the original .exe.
  const portableExeDir = context.env['PORTABLE_EXECUTABLE_DIR']?.trim()
  const anchorDir = portableExeDir ? resolve(portableExeDir) : context.platform === 'darwin'
    ? macAppParentDir(context.execPath)
    : context.exePath
      ? dirname(context.exePath)
      : null
  if (!anchorDir) return null

  const dataDir = join(anchorDir, PORTABLE_DATA_DIRNAME)
  if (isDirectory(dataDir)) return dataDir
  for (const legacyName of LEGACY_PORTABLE_DATA_DIRNAMES) {
    const legacyDir = join(anchorDir, legacyName)
    if (isDirectory(legacyDir)) return legacyDir
  }
  if (
    portableExeDir ||
    existsSync(join(anchorDir, PORTABLE_MARKER)) ||
    LEGACY_PORTABLE_MARKERS.some((marker) => existsSync(join(anchorDir, marker)))
  ) {
    return dataDir
  }
  return null
}

function ensureWritableDir(dir: string): void {
  mkdirSync(dir, { recursive: true })
  if (!isDirectory(dir)) {
    throw new Error('not a directory')
  }
  // Windows ignores directory read-only attributes in accessSync, so probe an
  // actual file create + delete to prove stores can persist here.
  const probe = join(dir, `.botloft-write-probe-${process.pid}-${Date.now()}`)
  let fd: number | undefined
  try {
    fd = openSync(probe, 'wx', 0o600)
  } finally {
    if (fd !== undefined) {
      try {
        closeSync(fd)
      } catch {
        /* ignore */
      }
    }
    try {
      unlinkSync(probe)
    } catch {
      /* ignore */
    }
  }
}

function resolveLegacyUserDataDir(appDataPath: string): string | null {
  try {
    const newUserData = resolveCompatibleProfilePath(appDataPath, true)
    const legacyUserData = join(appDataPath, 'bothub')
    const legacyHasData =
      existsSync(join(legacyUserData, 'Partitions')) ||
      existsSync(join(legacyUserData, 'grok-sand-tokens.json'))
    const newHasData =
      existsSync(join(newUserData, 'Partitions')) ||
      existsSync(join(newUserData, 'grok-sand-tokens.json')) ||
      existsSync(join(newUserData, 'cue-tokens.json'))
    if (existsSync(legacyUserData) && (legacyHasData || !existsSync(newUserData)) && !newHasData) {
      return legacyUserData
    }
  } catch {
    /* ignore */
  }
  return null
}

/** Branding must not reset where Electron reads an already paired profile. */
export function resolveCompatibleProfilePath(appDataPath: string, isPackaged: boolean): string {
  const names = isPackaged
    ? ['BotLoft', 'botloft', 'BoxLoft', 'boxloft', 'BotArk', 'botark']
    : ['botloft', 'boxloft', 'botark']
  for (const name of names) {
    const path = join(appDataPath, name)
    if (isDirectory(path)) return path
  }
  return join(appDataPath, names[0]!)
}

export function resolveUserDataDir(context: UserDataDirContext): UserDataDirResolution {
  const cliDir = findCliUserDataDir(context.argv)
  if (cliDir) return { source: 'cli', dir: cliDir }

  let portableCandidate: string | null = null
  try {
    portableCandidate = findPortableCandidate(context)
    if (portableCandidate) {
      ensureWritableDir(portableCandidate)
      return { source: 'portable', dir: portableCandidate }
    }
  } catch (error) {
    const reason = error instanceof Error ? error.message : String(error)
    const target = portableCandidate ?? context.defaultUserDataPath
    return {
      source: 'fallback',
      dir: context.defaultUserDataPath,
      warning: `[botloft] portable data directory "${target}" is not writable (${reason}); using "${context.defaultUserDataPath}"`
    }
  }

  const legacyDir = resolveLegacyUserDataDir(context.appDataPath)
  if (legacyDir) return { source: 'legacy', dir: legacyDir }
  return { source: 'default', dir: context.defaultUserDataPath }
}
