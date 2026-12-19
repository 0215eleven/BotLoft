/**
 * Shared types for Link Harness `/api/v2` + WebSocket integration.
 *
 * Link Harness stays an independent headless backend/plugin (`connector` + `server`),
 * while BotLoft acts as a unified desktop + mobile chat client over its V2 API.
 */
import type { MuseToolCallView } from './ipc'
import type { MuseApproval } from './museApprovals'

export const LINK_HARNESS_DEFAULT_URL = 'https://link-harness.ziyuegege.com'

export interface LinkHarnessConfig {
  serverUrl: string
  userId?: string
  email?: string
  displayName?: string
  connectorId?: string
  connectorName?: string
  runtimeType?: string
  runtimeId?: string
  runtimeName?: string
  defaultProjectId?: string
  defaultCwd?: string
}

export interface LinkHarnessLoginDraft {
  serverUrl: string
  email?: string
  password?: string
  accessToken?: string
  connectorId?: string
  connectorName?: string
  runtimeType?: string
  runtimeId?: string
  runtimeName?: string
  defaultProjectId?: string
  defaultCwd?: string
}

export interface LinkHarnessAuthStatus {
  signedIn: boolean
  config?: LinkHarnessConfig
  error?: string
}

export interface LinkHarnessConnector {
  id: string
  name: string
  deviceOs?: string | null
  connectorKind?: string | null
  status: 'online' | 'offline' | string
  lastSeenAt?: string | null
}

export interface LinkHarnessRuntime {
  connectorId: string
  runtimeId: string
  runtimeType: string
  name?: string
  displayName: string
  typeDisplayName?: string
  present?: boolean
  available?: boolean
  configured?: boolean
  active?: boolean
  status: string
}

export interface LinkHarnessProject {
  id: string
  name: string
  connectorId: string
  cwd?: string | null
}

export interface LinkHarnessSession {
  id: string
  connectorId: string
  projectId?: string | null
  runtime: string
  runtimeId?: string | null
  runtimeType?: string | null
  runtimeName?: string | null
  runtimeTypeDisplayName?: string | null
  title?: string | null
  cwd?: string | null
  status: string
  takeover: boolean
  connectorStatus?: string | null
  archived?: boolean
  unread?: boolean
  updatedSeq: number
  lastActivityAt?: string | null
  lastItemAt?: string | null
  sortAt?: string | null
  createdAt?: string | null
}

export interface LinkHarnessTimelineItem {
  id: string
  sessionId: string
  turnId?: string | null
  type: string
  status: string
  role?: string | null
  content?: Record<string, unknown> | null
  source?: Record<string, unknown> | null
  orderSeq: number
  revision?: number
  updatedSeq: number
  createdAt?: string
  updatedAt?: string
  completedAt?: string | null
}

export interface LinkHarnessNoticeAction {
  actionId: string
  label: string
  style?: string | null
  input?: {
    required?: boolean
    schema?: Record<string, unknown> | null
    uiSchema?: Record<string, unknown> | null
  }
}

export interface LinkHarnessNotice {
  noticeId: string
  type: string
  sessionId: string
  title: string
  message?: string | null
  severity?: string
  status: string
  interactionType?: string | null
  responseRequired?: boolean
  actions?: LinkHarnessNoticeAction[]
  context?: Record<string, unknown>
  metadata?: Record<string, unknown>
  expiresAt?: string | null
  revision?: number
  createdAt?: string | null
  resolvedAt?: string | null
}

export interface LinkHarnessChatMessage {
  id: string
  role: 'user' | 'bot'
  text: string
  createdAt: number
  tools?: MuseToolCallView[]
}

export interface LinkHarnessSessionSnapshot {
  session: LinkHarnessSession
  messages: LinkHarnessChatMessage[]
  approvals: MuseApproval[]
  notices: LinkHarnessNotice[]
  eventCursor?: string
  runtimeStatus?: string
}

export type LinkHarnessMainEvent =
  | {
      type: 'delta'
      accountId: string
      sessionId: string
      messageId: string
      text: string
      tools?: MuseToolCallView[]
    }
  | {
      type: 'done'
      accountId: string
      sessionId: string
      messageId: string
      text: string
      tools?: MuseToolCallView[]
      createdAt?: number
    }
  | {
      type: 'user_message'
      accountId: string
      sessionId: string
      messageId: string
      text: string
      createdAt: number
    }
  | {
      type: 'typing'
      accountId: string
      sessionId: string
      isTyping: boolean
    }
  | {
      type: 'status'
      accountId: string
      status: 'online' | 'busy' | 'attention' | 'offline' | 'error'
      detail?: string
    }
  | {
      type: 'approvals'
      accountId: string
      sessionId: string
      pending: MuseApproval[]
    }
  | {
      type: 'session_updated'
      accountId: string
      session: LinkHarnessSession
    }
  | {
      type: 'error'
      accountId: string
      sessionId?: string
      message: string
    }
