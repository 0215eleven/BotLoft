/**
 * Electron IPC registration for Link Harness `/api/v2` + WebSocket integration.
 */
import { BrowserWindow, ipcMain } from 'electron'
import type { ApprovalDecision } from '@shared/museApprovals'
import { LINK_HARNESS_CHANNELS } from '@shared/ipc'
import type {
  LinkHarnessConfig,
  LinkHarnessLoginDraft,
  LinkHarnessMainEvent
} from '@shared/linkHarness'
import {
  clearLinkHarnessAuth,
  createAndStartLinkHarnessSession,
  disposeAllLinkHarnessWatches,
  getLinkHarnessAuthStatus,
  getLinkHarnessSessionSnapshot,
  interruptLinkHarnessSession,
  listLinkHarnessConnectors,
  listLinkHarnessProjects,
  listLinkHarnessRuntimes,
  listLinkHarnessSessionApprovals,
  listLinkHarnessSessions,
  loginLinkHarness,
  respondLinkHarnessNotice,
  sendLinkHarnessMessage,
  setLinkHarnessTakeover,
  unwatchLinkHarnessSession,
  watchLinkHarnessSession
} from './linkHarnessClient'
import { listLinkHarnessAccounts, updateLinkHarnessConfig } from './linkHarnessStore'

let registered = false

function broadcastLinkHarnessEvent(event: LinkHarnessMainEvent): void {
  for (const win of BrowserWindow.getAllWindows()) {
    if (!win.isDestroyed()) {
      win.webContents.send(LINK_HARNESS_CHANNELS.event, event)
    }
  }
}

export function registerLinkHarnessIpc(): void {
  if (registered) return
  registered = true

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.login,
    async (_e, accountId: string, draft: LinkHarnessLoginDraft) => loginLinkHarness(accountId, draft)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.authStatus,
    async (_e, accountId: string, verifyRemote?: boolean) =>
      getLinkHarnessAuthStatus(accountId, verifyRemote)
  )

  ipcMain.handle(LINK_HARNESS_CHANNELS.listAccounts, async () => listLinkHarnessAccounts())

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.updateConfig,
    async (_e, accountId: string, patch: Partial<LinkHarnessConfig>) =>
      updateLinkHarnessConfig(accountId, patch)
  )

  ipcMain.handle(LINK_HARNESS_CHANNELS.clearAuth, async (_e, accountId: string) =>
    clearLinkHarnessAuth(accountId)
  )

  ipcMain.handle(LINK_HARNESS_CHANNELS.listConnectors, async (_e, accountId: string) =>
    listLinkHarnessConnectors(accountId)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.listRuntimes,
    async (_e, accountId: string, connectorId: string) =>
      listLinkHarnessRuntimes(accountId, connectorId)
  )

  ipcMain.handle(LINK_HARNESS_CHANNELS.listProjects, async (_e, accountId: string) =>
    listLinkHarnessProjects(accountId)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.listSessions,
    async (_e, accountId: string, options?: { all?: boolean; limit?: number }) =>
      listLinkHarnessSessions(accountId, options)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.getSnapshot,
    async (_e, accountId: string, sessionId: string, limit?: number) =>
      getLinkHarnessSessionSnapshot(accountId, sessionId, limit)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.createSession,
    async (
      _e,
      accountId: string,
      params: {
        text: string
        connectorId?: string
        projectId?: string
        cwd?: string
        runtimeType?: string
        runtimeId?: string
        title?: string
        clientMessageId?: string
      }
    ) => createAndStartLinkHarnessSession(accountId, params)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.sendMessage,
    async (
      _e,
      accountId: string,
      params: {
        sessionId: string
        text: string
        clientMessageId?: string
        autoTakeover?: boolean
      }
    ) => sendLinkHarnessMessage(accountId, params, broadcastLinkHarnessEvent)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.setTakeover,
    async (_e, accountId: string, sessionId: string, enabled: boolean) =>
      setLinkHarnessTakeover(accountId, sessionId, enabled, broadcastLinkHarnessEvent)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.interrupt,
    async (_e, accountId: string, sessionId: string) =>
      interruptLinkHarnessSession(accountId, sessionId)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.listApprovals,
    async (_e, accountId: string, sessionId?: string) =>
      listLinkHarnessSessionApprovals(accountId, sessionId)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.respondNotice,
    async (
      _e,
      accountId: string,
      sessionId: string,
      noticeId: string,
      decision: ApprovalDecision
    ) => respondLinkHarnessNotice(accountId, sessionId, noticeId, decision)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.watchSession,
    async (_e, accountId: string, sessionId: string) =>
      watchLinkHarnessSession(accountId, sessionId, broadcastLinkHarnessEvent)
  )

  ipcMain.handle(
    LINK_HARNESS_CHANNELS.unwatchSession,
    async (_e, accountId: string, sessionId?: string) => {
      unwatchLinkHarnessSession(accountId, sessionId)
      return { ok: true as const }
    }
  )
}

export { disposeAllLinkHarnessWatches }
