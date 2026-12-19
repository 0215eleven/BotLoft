/**
 * Unified main-process lifecycle registry for all 11 supported AI agent platforms.
 *
 * Centralizes IPC registration (`app.whenReady`) and teardown (`before-quit`)
 * so every platform follows one deterministic startup and reverse-order shutdown
 * sequence without scattered manual calls in `src/main/index.ts`.
 */
import type { BrowserWindow } from 'electron'
import type { VaultStatusRequest } from '@shared/ipc'
import { registerMuseIpc, disposeAllMuseManagers } from './muse/museIpc'
import { registerGrokIpc } from './grok/grokIpc'
import { stopGrokAccountWatch } from './grok/grokWatchManager'
import { registerHarkIpc } from './hark/harkIpc'
import { cancelHarkWatch } from './hark/harkClient'
import { registerDotIpc } from './dot/dotIpc'
import { closeCelsiusWatcher } from './dot/dotClient'
import { registerHermesIpc } from './hermes/hermesIpc'
import { cancelAllHermesRuns } from './hermes/hermesClient'
import { registerAntigravityIpc } from './antigravity/antigravityIpc'
import { cancelAllAntigravityRuns } from './antigravity/antigravityClient'
import { registerCueIpc } from './cue/cueIpc'
import { stopCueAccountWatch } from './cue/cueWatchManager'
import { registerGeminiIpc, disposeGeminiIpc } from './gemini/geminiIpc'
import { registerGeminiWebIpc } from './gemini-web/geminiWebIpc'
import { cancelAllGeminiWebRuns } from './gemini-web/geminiWebClient'
import { registerDsBotIpc } from './dsbot/dsBotIpc'
import { cancelAllDsBotRuns } from './dsbot/dsBotClient'
import { registerOrcaIpc, cancelAllOrcaRuns } from './orca/orcaIpc'

export type MainPlatformId = NonNullable<VaultStatusRequest['platformId']>

export interface MainPlatformContext {
  getMainWindow: () => BrowserWindow | null
}

export interface MainPlatformModule {
  readonly id: MainPlatformId
  readonly register: (ctx: MainPlatformContext) => void
  readonly shutdown: () => void
}

export const MAIN_PLATFORM_MODULES: readonly MainPlatformModule[] = [
  {
    id: 'meta-muse',
    register: () => registerMuseIpc(),
    shutdown: () => disposeAllMuseManagers()
  },
  {
    id: 'grok',
    register: () => registerGrokIpc(),
    shutdown: () => stopGrokAccountWatch('*')
  },
  {
    id: 'hark',
    register: () => registerHarkIpc(),
    shutdown: () => cancelHarkWatch('*')
  },
  {
    id: 'dot',
    register: () => registerDotIpc(),
    shutdown: () => closeCelsiusWatcher('*')
  },
  {
    id: 'hermes',
    register: () => registerHermesIpc(),
    shutdown: () => cancelAllHermesRuns('*')
  },
  {
    id: 'antigravity',
    register: () => registerAntigravityIpc(),
    shutdown: () => cancelAllAntigravityRuns('*')
  },
  {
    id: 'cue',
    register: () => registerCueIpc(),
    shutdown: () => stopCueAccountWatch('*')
  },
  {
    id: 'gemini',
    register: ({ getMainWindow }) => registerGeminiIpc(getMainWindow),
    shutdown: () => disposeGeminiIpc()
  },
  {
    id: 'gemini-web',
    register: () => registerGeminiWebIpc(),
    shutdown: () => cancelAllGeminiWebRuns('*')
  },
  {
    id: 'ds-bot',
    register: () => registerDsBotIpc(),
    shutdown: () => cancelAllDsBotRuns('*')
  },
  {
    id: 'orca',
    register: ({ getMainWindow }) => registerOrcaIpc(getMainWindow),
    shutdown: () => cancelAllOrcaRuns('*')
  }
]

/** Register every platform's IPC handlers in declared startup order. */
export function registerMainPlatforms(
  ctx: MainPlatformContext,
  modules: readonly MainPlatformModule[] = MAIN_PLATFORM_MODULES
): void {
  for (const mod of modules) {
    mod.register(ctx)
  }
}

/**
 * Tear down every platform in reverse registration order (`meta-muse` last).
 * Errors in one platform never block shutdown of the remaining platforms.
 */
export function shutdownMainPlatforms(
  modules: readonly MainPlatformModule[] = MAIN_PLATFORM_MODULES,
  onError?: (id: MainPlatformId, error: unknown) => void
): void {
  for (let i = modules.length - 1; i >= 0; i--) {
    const mod = modules[i]!
    try {
      mod.shutdown()
    } catch (error) {
      if (onError) {
        onError(mod.id, error)
      } else {
        console.error(
          `[botloft] platform shutdown failed (${mod.id}):`,
          error instanceof Error ? error.message : error
        )
      }
    }
  }
}
