import { spawn } from 'node:child_process'
import { realpath } from 'node:fs/promises'
import { basename, isAbsolute } from 'node:path'
import { app, dialog, ipcMain, type BrowserWindow } from 'electron'
import { CODEX_PREVIEW_CHANNEL, type CodexPreviewResult } from '@shared/codexPreview'
import { openCodexReadTransport } from './readTransport'
import { CodexThreadReader } from './threadReader'

export function registerCodexPreviewIpc(getMainWindow: () => BrowserWindow | null): void {
  let busy = false
  ipcMain.handle(CODEX_PREVIEW_CHANNEL, async (event): Promise<CodexPreviewResult> => {
    const win = getMainWindow()
    if (!win || win.isDestroyed() || event.sender !== win.webContents ||
        event.senderFrame !== win.webContents.mainFrame) {
      return { status: 'error', message: 'Open the local BotLoft desktop settings to use this preview.' }
    }
    if (busy) return { status: 'error', message: 'A Codex preview is already running.' }
    busy = true
    try {
      const folder = await dialog.showOpenDialog(win, {
        title: 'Choose the existing Codex project folder',
        properties: ['openDirectory']
      })
      if (folder.canceled || !folder.filePaths[0]) return { status: 'cancelled' }
      const chosen = await dialog.showOpenDialog(win, {
        title: 'Choose the installed Codex CLI (codex or codex.exe)',
        properties: ['openFile'],
        ...(process.platform === 'win32' ? { filters: [{ name: 'Codex executable', extensions: ['exe'] }] } : {})
      })
      const executable = chosen.filePaths[0]
      if (chosen.canceled || !executable || win.isDestroyed()) return { status: 'cancelled' }
      if (!isAbsolute(executable) || !/^codex(?:\.exe)?$/i.test(basename(executable))) {
        return { status: 'error', message: 'Select the installed Codex executable, not a shell script.' }
      }
      const projectRoot = await realpath(folder.filePaths[0])
      const child = spawn(executable, ['app-server', '--listen', 'stdio://'], {
        cwd: app.getPath('home'),
        shell: false,
        windowsHide: true,
        stdio: ['pipe', 'pipe', 'ignore']
      })
      const transport = await openCodexReadTransport(child)
      try {
        const reader = new CodexThreadReader(
          (method, params) => transport.request(method, method === 'thread/list'
            ? { ...params, useStateDbOnly: true }
            : params),
          projectRoot
        )
        const batch = await reader.list()
        return { status: 'ok', threads: batch.threads, hasMore: batch.nextCursor !== null }
      } finally {
        transport.close()
      }
    } catch (error) {
      const message = error instanceof Error ? error.message : ''
      // Avoid surfacing filesystem paths, command arguments or raw subprocess output.
      return { status: 'error', message: /^Codex (app-server closed|metadata request timed out|rejected the metadata request)/.test(message)
        ? message
        : 'Unable to list local Codex sessions. Check the installed CLI and selected project.' }
    } finally {
      busy = false
    }
  })
}
