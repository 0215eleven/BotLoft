export const CODEX_PREVIEW_CHANNEL = 'bothub:codex-native:preview-project'

export type CodexPreviewResult =
  | { status: 'cancelled' }
  | { status: 'error'; message: string }
  | {
      status: 'ok'
      threads: Array<{ id: string; title: string | null; updatedAt: number | null }>
      hasMore: boolean
    }

export interface CodexPreviewBridge {
  previewProject: () => Promise<CodexPreviewResult>
}
