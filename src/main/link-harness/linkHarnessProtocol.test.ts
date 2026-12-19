import { describe, expect, it } from 'vitest'
import { pbkdf2Sync } from 'node:crypto'
import type { LinkHarnessNotice, LinkHarnessSession, LinkHarnessTimelineItem } from '@shared/linkHarness'
import {
  LINK_HARNESS_PBKDF2_ITERATIONS,
  LINK_HARNESS_VERIFIER_BYTES,
  buildLinkHarnessApiUrl,
  buildLinkHarnessSessionWsUrl,
  decodeLinkHarnessApprovalId,
  deriveLinkHarnessPasswordVerifier,
  encodeLinkHarnessApprovalId,
  filterLinkHarnessSessions,
  normalizeLinkHarnessServerUrl,
  noticesToApprovals,
  resolveLinkHarnessNoticeActionId,
  timelineItemsToChatMessages
} from './linkHarnessProtocol'

describe('linkHarnessProtocol', () => {
  describe('URL normalization & WS derivation', () => {
    it('strips trailing slashes and accidental /api/v2 suffix', () => {
      expect(normalizeLinkHarnessServerUrl('https://link-harness.ziyuegege.com/api/v2/')).toBe(
        'https://link-harness.ziyuegege.com'
      )
      expect(normalizeLinkHarnessServerUrl('http://127.0.0.1:4100/')).toBe('http://127.0.0.1:4100')
    })

    it('rejects non-HTTPS remote URLs', () => {
      expect(() => normalizeLinkHarnessServerUrl('http://example.com')).toThrow(/HTTPS/)
    })

    it('builds API and WebSocket URLs properly', () => {
      expect(buildLinkHarnessApiUrl('https://lh.example.com/', '/connectors')).toBe(
        'https://lh.example.com/api/v2/connectors'
      )
      expect(buildLinkHarnessSessionWsUrl('https://lh.example.com', 'sess/1', 'tk_abc')).toBe(
        'wss://lh.example.com/api/v2/sessions/sess%2F1/ws?ticket=tk_abc'
      )
      expect(buildLinkHarnessSessionWsUrl('http://localhost:4100', 'sess-1', 'tk_abc')).toBe(
        'ws://localhost:4100/api/v2/sessions/sess-1/ws?ticket=tk_abc'
      )
    })
  })

  describe('PBKDF2 password verifier', () => {
    it('matches Link Harness PBKDF2-HMAC-SHA256 120k base64url spec', () => {
      const expected = pbkdf2Sync(
        Buffer.from('my-secret-pass', 'utf8'),
        Buffer.from('salt-12345', 'utf8'),
        LINK_HARNESS_PBKDF2_ITERATIONS,
        LINK_HARNESS_VERIFIER_BYTES,
        'sha256'
      ).toString('base64url')
      const actual = deriveLinkHarnessPasswordVerifier('my-secret-pass', 'salt-12345')
      expect(actual).toBe(expected)
      expect(actual).not.toContain('=')
    })
  })

  describe('timelineItemsToChatMessages', () => {
    it('groups reasoning, tool calls, and file edits onto the following assistant reply', () => {
      const items: LinkHarnessTimelineItem[] = [
        {
          id: 'm1',
          sessionId: 's1',
          type: 'message',
          role: 'user',
          status: 'done',
          orderSeq: 1,
          updatedSeq: 1,
          createdAt: '2026-12-19T10:00:00.000Z',
          content: { text: 'Fix the failing test' }
        },
        {
          id: 'r1',
          sessionId: 's1',
          type: 'reasoning',
          status: 'done',
          orderSeq: 2,
          updatedSeq: 2,
          createdAt: '2026-12-19T10:00:01.000Z',
          content: { summary: 'Checking vitest output' }
        },
        {
          id: 't1',
          sessionId: 's1',
          type: 'tool',
          status: 'completed',
          orderSeq: 3,
          updatedSeq: 3,
          createdAt: '2026-12-19T10:00:02.000Z',
          content: { name: 'Bash', input: { command: 'npm test' } }
        },
        {
          id: 'f1',
          sessionId: 's1',
          type: 'file_change',
          status: 'completed',
          orderSeq: 4,
          updatedSeq: 4,
          createdAt: '2026-12-19T10:00:03.000Z',
          content: { path: 'src/index.ts', action: 'modify' }
        },
        {
          id: 'm2',
          sessionId: 's1',
          type: 'message',
          role: 'assistant',
          status: 'done',
          orderSeq: 5,
          updatedSeq: 5,
          createdAt: '2026-12-19T10:00:04.000Z',
          content: { text: 'All tests pass now.' }
        }
      ]

      const msgs = timelineItemsToChatMessages(items)
      expect(msgs).toHaveLength(2)
      expect(msgs[0]).toMatchObject({ id: 'm1', role: 'user', text: 'Fix the failing test' })
      expect(msgs[1]).toMatchObject({ id: 'm2', role: 'bot', text: 'All tests pass now.' })
      expect(msgs[1].tools?.map((t) => [t.name, t.toolType, t.summary])).toEqual([
        ['Thinking', 'thought', 'Checking vitest output'],
        ['Bash', 'tool', 'npm test'],
        ['File · modify', 'file_change', 'src/index.ts']
      ])
    })

    it('emits an in-progress bot bubble when tools are running before any assistant text', () => {
      const items: LinkHarnessTimelineItem[] = [
        {
          id: 'u1',
          sessionId: 's1',
          type: 'message',
          role: 'user',
          status: 'done',
          orderSeq: 1,
          updatedSeq: 1,
          content: { text: 'Run build' }
        },
        {
          id: 't1',
          sessionId: 's1',
          type: 'tool',
          status: 'running',
          orderSeq: 2,
          updatedSeq: 2,
          content: { name: 'Shell', input: { command: 'npm run build' } }
        }
      ]

      const msgs = timelineItemsToChatMessages(items)
      expect(msgs).toHaveLength(2)
      expect(msgs[1].role).toBe('bot')
      expect(msgs[1].text).toBe('')
      expect(msgs[1].tools).toEqual([
        { id: 't1', name: 'Shell', toolType: 'tool', status: 'running', summary: 'npm run build' }
      ])
    })
  })

  describe('approvals & notices', () => {
    it('encodes and decodes compound session::notice approval IDs', () => {
      const encoded = encodeLinkHarnessApprovalId('sess:1', 'notice/42')
      expect(decodeLinkHarnessApprovalId(encoded)).toEqual({
        sessionId: 'sess:1',
        noticeId: 'notice/42'
      })
      expect(decodeLinkHarnessApprovalId('plain-id')).toBeNull()
    })

    it('maps open response-required notices into MuseApproval and resolves actionIds', () => {
      const notices: LinkHarnessNotice[] = [
        {
          noticeId: 'n1',
          sessionId: 's1',
          type: 'approval',
          status: 'open',
          responseRequired: true,
          title: 'Allow Bash command',
          message: 'Run git status',
          actions: [
            { actionId: 'accept', label: 'Allow once' },
            { actionId: 'accept_for_session', label: 'Allow session' },
            { actionId: 'decline', label: 'Deny' }
          ]
        },
        {
          noticeId: 'n2',
          sessionId: 's1',
          type: 'approval',
          status: 'resolved',
          responseRequired: true,
          title: 'Already handled'
        }
      ]

      const approvals = noticesToApprovals(notices, 's1', 'Codex')
      expect(approvals).toHaveLength(1)
      expect(approvals[0].id).toBe(encodeLinkHarnessApprovalId('s1', 'n1'))
      expect(approvals[0].decisionOptions).toEqual(['allow_once', 'allow_session', 'deny'])

      expect(resolveLinkHarnessNoticeActionId('allow_once', notices[0])).toBe('accept')
      expect(resolveLinkHarnessNoticeActionId('allow_session', notices[0])).toBe('accept_for_session')
      expect(resolveLinkHarnessNoticeActionId('deny', notices[0])).toBe('decline')
      expect(resolveLinkHarnessNoticeActionId('allow_once')).toBe('approve')
      expect(resolveLinkHarnessNoticeActionId('deny')).toBe('reject')
    })
  })

  describe('filterLinkHarnessSessions', () => {
    it('filters out archived sessions and matches connector + runtime', () => {
      const sessions: LinkHarnessSession[] = [
        { id: 's1', connectorId: 'c1', runtime: 'codex', runtimeId: 'codex-1', runtimeType: 'codex', title: 'A', status: 'active', takeover: false, updatedSeq: 1 },
        { id: 's2', connectorId: 'c1', runtime: 'claude', runtimeId: 'claude-1', runtimeType: 'claude', title: 'B', status: 'active', takeover: false, updatedSeq: 2 },
        { id: 's3', connectorId: 'c1', runtime: 'codex', runtimeId: 'codex-1', runtimeType: 'codex', title: 'Old', status: 'idle', takeover: false, updatedSeq: 3, archived: true },
        { id: 's4', connectorId: 'c2', runtime: 'codex', runtimeId: 'codex-1', runtimeType: 'codex', title: 'Other PC', status: 'active', takeover: false, updatedSeq: 4 }
      ]

      const filtered = filterLinkHarnessSessions(sessions, {
        connectorId: 'c1',
        runtimeId: 'codex-1',
        runtimeType: 'codex'
      })
      expect(filtered.map((s) => s.id)).toEqual(['s1'])
    })
  })
})
