import type { Bot } from '@/types'

export async function cancelPlatformTurn(bot: Bot): Promise<void> {
  const bridge = typeof window === 'undefined' ? undefined : window.electron
  if (bot.platformId === 'meta-muse' && bridge?.muse?.cancelChat) {
    await bridge.muse.cancelChat(bot.activeAccountId, bot.activeSessionId)
  } else if (bot.platformId === 'grok' && bot.selectedAgentId && bridge?.grok?.rpc) {
    await bridge.grok
      .rpc({
        accountId: bot.activeAccountId,
        op: 'call',
        method: 'InterruptGrokBotAgentRun',
        params: {
          agent_id: bot.selectedAgentId,
          reason: 'user_interrupt',
          ...(bot.activeSessionId ? { session_id: bot.activeSessionId } : {})
        }
      })
      .catch(() => undefined)
  } else if (bot.platformId === 'hark' && bridge?.hark?.rpc) {
    await Promise.all([
      bridge.hark
        .rpc({
          accountId: bot.activeAccountId,
          op: 'call',
          method: 'POST',
          path: '/messages/pause-agent',
          body: bot.activeSessionId ? { conversationId: bot.activeSessionId } : {}
        })
        .catch(() => undefined),
      bridge.hark
        .rpc({
          accountId: bot.activeAccountId,
          op: 'call',
          method: 'POST',
          path: '/messages/stop-tool',
          body: bot.activeSessionId ? { conversationId: bot.activeSessionId } : {}
        })
        .catch(() => undefined)
    ])
  } else if (bot.platformId === 'dot' && bridge?.dot?.rpc) {
    await bridge.dot
      .rpc({
        accountId: bot.activeAccountId,
        op: 'cancelTurn'
      })
      .catch(() => undefined)
  } else if (bot.platformId === 'gemini') {
    await bridge?.gemini?.cancelChat(bot.activeAccountId, { conversationId: bot.id, sessionId: bot.activeSessionId })
  } else if (bot.platformId === 'antigravity' && bridge?.antigravity?.cancelRun) {
    await bridge.antigravity.cancelRun(bot.activeAccountId).catch(() => undefined)
  } else if (bot.platformId === 'gemini-web' && bridge?.geminiWeb?.cancelRun) {
    await bridge.geminiWeb.cancelRun(bot.activeAccountId).catch(() => undefined)
  } else if (bot.platformId === 'link-harness' && bot.activeSessionId && bridge?.linkHarness?.interrupt) {
    await bridge.linkHarness.interrupt(bot.activeAccountId, bot.activeSessionId).catch(() => undefined)
  } else if (bot.platformId === 'cue' && bridge?.cue?.rpc) {
    const res = await bridge.cue.rpc({
      accountId: bot.activeAccountId,
      op: 'stopRun',
      ...(bot.activeSessionId ? { sessionId: bot.activeSessionId } : {}),
      ...(bot.selectedAgentId ? { agentId: bot.selectedAgentId } : {})
    })
    if (res && res.ok === false) {
      throw new Error(res.message || '未能确认停止 Cue 运行')
    }
  }
}
