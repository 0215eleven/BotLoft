import Foundation
import UIKit
import WebKit

/// Per-platform DOM selector recipe for driving a logged-in Web Shell agent from a local
/// multi-agent Collaboration Room without reverse-engineering private streaming protocols.
public struct WebRoomDOMAdapter: Equatable, Sendable {
    public let platformId: PlatformId
    public let inputSelectors: [String]
    public let sendButtonSelectors: [String]
    public let assistantSelectors: [String]
    public let streamingSelectors: [String]
    public let stopButtonSelectors: [String]

    public init(
        platformId: PlatformId,
        inputSelectors: [String],
        sendButtonSelectors: [String],
        assistantSelectors: [String],
        streamingSelectors: [String],
        stopButtonSelectors: [String]
    ) {
        self.platformId = platformId
        self.inputSelectors = inputSelectors
        self.sendButtonSelectors = sendButtonSelectors
        self.assistantSelectors = assistantSelectors
        self.streamingSelectors = streamingSelectors
        self.stopButtonSelectors = stopButtonSelectors
    }

    public static let universalInputSelectors: [String] = [
        "[contenteditable=\"true\"][role=\"textbox\"]",
        "textarea:not([disabled]):not([readonly])",
        "[contenteditable=\"true\"]"
    ]

    public static let universalSendSelectors: [String] = [
        "button[data-testid*=\"send\" i]:not([disabled])",
        "button[aria-label*=\"Send\" i]:not([disabled])",
        "button[aria-label*=\"发送\"]:not([disabled])",
        "button[type=\"submit\"]:not([disabled])"
    ]

    public static let universalStreamingSelectors: [String] = [
        "button[aria-label*=\"Stop\" i]",
        "button[aria-label*=\"停止\"]",
        "button[data-testid*=\"stop\" i]",
        "[data-is-streaming=\"true\"]",
        "[aria-busy=\"true\"]"
    ]

    public static let universalStopSelectors: [String] = [
        "button[data-testid*=\"stop\" i]",
        "button[aria-label*=\"Stop\" i]",
        "button[aria-label*=\"停止\"]"
    ]

    public static func adapter(for platform: PlatformId) -> WebRoomDOMAdapter {
        switch platform {
        case .hark:
            return WebRoomDOMAdapter(
                platformId: .hark,
                inputSelectors: [
                    "textarea[placeholder]",
                    "textarea:not([disabled])",
                    "[contenteditable=\"true\"][role=\"textbox\"]",
                    "[contenteditable=\"true\"]"
                ],
                sendButtonSelectors: [
                    "button[aria-label*=\"Send\" i]:not([disabled])",
                    "button[aria-label*=\"发送\"]:not([disabled])",
                    "button[data-testid*=\"send\" i]:not([disabled])",
                    "button[type=\"submit\"]:not([disabled])"
                ],
                assistantSelectors: [
                    "[data-role=\"assistant\"]",
                    "[data-message-author=\"assistant\"]",
                    "[data-author=\"assistant\"]",
                    "[class*=\"assistant\" i] [class*=\"prose\" i]",
                    "[class*=\"assistant\" i]",
                    "[class*=\"markdown\" i]",
                    "article"
                ],
                streamingSelectors: universalStreamingSelectors + [
                    "[class*=\"streaming\" i]",
                    "[class*=\"typing\" i]"
                ],
                stopButtonSelectors: universalStopSelectors
            )

        case .geminiWeb, .geminiOAuth:
            return WebRoomDOMAdapter(
                platformId: platform,
                inputSelectors: [
                    "rich-textarea .ql-editor[contenteditable=\"true\"]",
                    ".ql-editor[contenteditable=\"true\"]",
                    "[contenteditable=\"true\"][role=\"textbox\"]",
                    "textarea"
                ],
                sendButtonSelectors: [
                    "button.send-button:not([disabled])",
                    "button[aria-label*=\"Send\" i]:not([disabled])",
                    "button[aria-label*=\"发送\"]:not([disabled])"
                ] + universalSendSelectors,
                assistantSelectors: [
                    "model-response .markdown",
                    "model-response message-content",
                    "model-response",
                    ".response-container .markdown"
                ],
                streamingSelectors: [
                    "button[aria-label*=\"Stop response\" i]",
                    "button.stop-button",
                    "model-response [aria-busy=\"true\"]"
                ] + universalStreamingSelectors,
                stopButtonSelectors: [
                    "button[aria-label*=\"Stop response\" i]",
                    "button.stop-button"
                ] + universalStopSelectors
            )

        case .dot:
            return WebRoomDOMAdapter(
                platformId: .dot,
                inputSelectors: [
                    "#prompt-textarea",
                    "div[contenteditable=\"true\"]#prompt-textarea",
                    "textarea[data-id]",
                    "textarea:not([disabled])",
                    "[contenteditable=\"true\"][role=\"textbox\"]"
                ],
                sendButtonSelectors: [
                    "button[data-testid=\"send-button\"]:not([disabled])",
                    "button[data-testid=\"fruitjuice-send-button\"]:not([disabled])"
                ] + universalSendSelectors,
                assistantSelectors: [
                    "[data-message-author-role=\"assistant\"] .markdown",
                    "[data-message-author-role=\"assistant\"]",
                    "article [class*=\"markdown\" i]",
                    "article"
                ],
                streamingSelectors: [
                    "button[data-testid=\"stop-button\"]",
                    ".result-streaming"
                ] + universalStreamingSelectors,
                stopButtonSelectors: [
                    "button[data-testid=\"stop-button\"]"
                ] + universalStopSelectors
            )

        case .metaMuse:
            return WebRoomDOMAdapter(
                platformId: .metaMuse,
                inputSelectors: [
                    "textarea:not([disabled])",
                    "[contenteditable=\"true\"][role=\"textbox\"]",
                    "[contenteditable=\"true\"]"
                ],
                sendButtonSelectors: universalSendSelectors,
                assistantSelectors: [
                    "[data-role=\"assistant\"]",
                    "[data-author=\"assistant\"]",
                    "[class*=\"assistant\" i]",
                    "[class*=\"markdown\" i]",
                    "article"
                ],
                streamingSelectors: universalStreamingSelectors,
                stopButtonSelectors: universalStopSelectors
            )

        case .grok:
            return WebRoomDOMAdapter(
                platformId: .grok,
                inputSelectors: [
                    "textarea:not([disabled])",
                    "[contenteditable=\"true\"][role=\"textbox\"]",
                    "[contenteditable=\"true\"]"
                ],
                sendButtonSelectors: [
                    "button[aria-label*=\"Submit\" i]:not([disabled])"
                ] + universalSendSelectors,
                assistantSelectors: [
                    "[data-testid*=\"message\" i] [class*=\"markdown\" i]",
                    ".message-bubble",
                    "[class*=\"response\" i] [class*=\"markdown\" i]",
                    "[class*=\"markdown\" i]",
                    "article"
                ],
                streamingSelectors: universalStreamingSelectors,
                stopButtonSelectors: universalStopSelectors
            )

        case .antigravity, .cue, .hermes, .orca:
            return WebRoomDOMAdapter(
                platformId: platform,
                inputSelectors: universalInputSelectors,
                sendButtonSelectors: universalSendSelectors,
                assistantSelectors: [
                    "[data-message-author-role=\"assistant\"]",
                    "[data-role=\"assistant\"]",
                    "[class*=\"markdown\" i]",
                    "article"
                ],
                streamingSelectors: universalStreamingSelectors,
                stopButtonSelectors: universalStopSelectors
            )
        }
    }
}

public enum WebRoomStabilizeOutcome: Equatable, Sendable {
    case waiting
    case streaming(String)
    case settled(String)
}

/// Pure streaming settlement state machine used by `WebRoomDOMBridge` to detect when a web
/// assistant's streamed DOM reply has finished updating.
public struct WebRoomReplyStabilizer: Equatable, Sendable {
    public private(set) var lastText: String = ""
    public private(set) var stableTicks: Int = 0
    public let requiredStableTicks: Int

    public init(requiredStableTicks: Int = 5) {
        self.requiredStableTicks = max(1, requiredStableTicks)
    }

    /// Removes accidental echoes where a generic container selector picks up the user's own prompt.
    public static func cleanAssistantText(_ raw: String, sentPrompt: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cleanPrompt = sentPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPrompt.isEmpty {
            if trimmed == cleanPrompt {
                return ""
            }
            if cleanPrompt.count >= 16 && trimmed.hasPrefix(cleanPrompt) {
                let remainder = trimmed.dropFirst(cleanPrompt.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return remainder
            }
        }
        return trimmed
    }

    public mutating func observe(
        text rawText: String,
        sentPrompt: String,
        isStreaming: Bool,
        hasNewReply: Bool
    ) -> WebRoomStabilizeOutcome {
        let cleaned = Self.cleanAssistantText(rawText, sentPrompt: sentPrompt)
        guard hasNewReply, !cleaned.isEmpty else {
            return .waiting
        }
        if cleaned != lastText {
            lastText = cleaned
            stableTicks = 0
            return .streaming(cleaned)
        }
        if isStreaming {
            stableTicks = 0
            return .waiting
        }
        stableTicks += 1
        if stableTicks >= requiredStableTicks {
            return .settled(lastText)
        }
        return .waiting
    }
}

/// Pure JavaScript snippet builders for inspecting, submitting to, streaming from, and stopping
/// web-based AI chat interfaces.
public enum WebRoomDOMScripts {
    private static func jsonArray(_ items: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: items),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let str = String(data: data, encoding: .utf8),
              str.count >= 2 else {
            return "\"\""
        }
        return String(str.dropFirst().dropLast())
    }

    private static let sharedHelpersJS = #"""
    function isVisible(el) {
      if (!el) return false;
      var style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') < 0.05) return false;
      var rect = el.getBoundingClientRect();
      return rect.width > 4 && rect.height > 4;
    }
    function findFirstVisible(selectors) {
      for (var i = 0; i < selectors.length; i++) {
        try {
          var list = document.querySelectorAll(selectors[i]);
          for (var j = 0; j < list.length; j++) {
            if (isVisible(list[j])) return list[j];
          }
        } catch (e) {}
      }
      return null;
    }
    function collectAssistantTexts(selectors) {
      for (var i = 0; i < selectors.length; i++) {
        try {
          var list = document.querySelectorAll(selectors[i]);
          var texts = [];
          for (var j = 0; j < list.length; j++) {
            var node = list[j];
            if (!isVisible(node)) continue;
            var t = (node.innerText || node.textContent || '').trim();
            if (t.length > 0) texts.push(t);
          }
          if (texts.length > 0) return texts;
        } catch (e) {}
      }
      return [];
    }
    function looksLikeLoginPage() {
      var path = (window.location.pathname || '').toLowerCase();
      if (path.indexOf('/login') >= 0 || path.indexOf('/signin') >= 0 || path.indexOf('/auth') >= 0) {
        return true;
      }
      var pw = document.querySelector('input[type="password"]');
      return !!(pw && isVisible(pw));
    }
    """#

    public static func snapshotScript(adapter: WebRoomDOMAdapter) -> String {
        let inputs = jsonArray(adapter.inputSelectors)
        let assistants = jsonArray(adapter.assistantSelectors)
        return """
        (function () {
          \(sharedHelpersJS)
          var inputEl = findFirstVisible(\(inputs));
          var texts = collectAssistantTexts(\(assistants));
          var needsSignIn = !inputEl && looksLikeLoginPage();
          return JSON.stringify({
            ready: !!inputEl,
            needsSignIn: needsSignIn,
            count: texts.length,
            lastText: texts.length > 0 ? texts[texts.length - 1] : ''
          });
        })();
        """
    }

    public static func submitScript(adapter: WebRoomDOMAdapter, prompt: String) -> String {
        let inputs = jsonArray(adapter.inputSelectors)
        let sends = jsonArray(adapter.sendButtonSelectors)
        let promptJSON = jsonString(prompt)
        return """
        (function () {
          \(sharedHelpersJS)
          var el = findFirstVisible(\(inputs));
          if (!el) return JSON.stringify({ ok: false, reason: 'composer_not_found' });
          var text = \(promptJSON);
          el.focus();
          if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {
            var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            var desc = Object.getOwnPropertyDescriptor(proto, 'value');
            if (desc && desc.set) { desc.set.call(el, text); } else { el.value = text; }
            el.dispatchEvent(new InputEvent('input', { bubbles: true, cancelable: true, data: text, inputType: 'insertText' }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          } else {
            try {
              var sel = window.getSelection();
              var range = document.createRange();
              range.selectNodeContents(el);
              sel.removeAllRanges();
              sel.addRange(range);
              var inserted = document.execCommand && document.execCommand('insertText', false, text);
              if (!inserted) {
                el.textContent = text;
                el.dispatchEvent(new InputEvent('input', { bubbles: true, cancelable: true, data: text, inputType: 'insertText' }));
              }
            } catch (e) {
              el.textContent = text;
              el.dispatchEvent(new Event('input', { bubbles: true }));
            }
          }
          setTimeout(function () {
            var btn = findFirstVisible(\(sends));
            if (btn) {
              btn.click();
              return;
            }
            el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
            el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
          }, 120);
          return JSON.stringify({ ok: true, reason: '' });
        })();
        """
    }

    public static func pollReplyScript(
        adapter: WebRoomDOMAdapter,
        beforeCount: Int,
        beforeLastText: String
    ) -> String {
        let assistants = jsonArray(adapter.assistantSelectors)
        let streaming = jsonArray(adapter.streamingSelectors)
        let prevTextJSON = jsonString(beforeLastText)
        return """
        (function () {
          \(sharedHelpersJS)
          var texts = collectAssistantTexts(\(assistants));
          var isStreaming = !!findFirstVisible(\(streaming));
          var count = texts.length;
          var latest = count > 0 ? texts[count - 1] : '';
          var prevText = \(prevTextJSON);
          var hasNewReply = (count > \(beforeCount)) || (count > 0 && latest !== prevText && latest.length > 0);
          return JSON.stringify({
            hasNewReply: hasNewReply,
            text: hasNewReply ? latest : '',
            isStreaming: isStreaming,
            count: count
          });
        })();
        """
    }

    public static func stopGenerationScript(adapter: WebRoomDOMAdapter) -> String {
        let stops = jsonArray(adapter.stopButtonSelectors)
        return """
        (function () {
          \(sharedHelpersJS)
          var btn = findFirstVisible(\(stops));
          if (btn) { btn.click(); return true; }
          return false;
        })();
        """
    }
}

public enum WebRoomDOMError: LocalizedError, Sendable {
    case notSignedIn(String)
    case composerNotFound(String)
    case submitFailed(String, String)
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.WebBridge.NotSignedIn", defaultValue: "%@ needs sign-in. Open it in Chats and sign in first."),
                name
            )
        case .composerNotFound(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.WebBridge.ComposerNotFound", defaultValue: "Could not find the chat input on %@. Open it in Chats to finish loading."),
                name
            )
        case .submitFailed(let name, let reason):
            return String.localizedStringWithFormat(
                String(localized: "Room.WebBridge.SubmitFailed", defaultValue: "Could not send message to %@ (%@)."),
                name,
                reason
            )
        case .timedOut(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.WebBridge.TimedOut", defaultValue: "%@ did not finish replying in time."),
                name
            )
        }
    }
}

/// Hosts off-screen WebViews inside the active UIWindow at `alpha = 0.01` with mobile viewport bounds
/// so iOS WebKit keeps timers, React hydration, and SSE/WebSocket streaming alive during Room turns.
@MainActor
private final class WebRoomOffscreenHost {
    static let shared = WebRoomOffscreenHost()

    private weak var containerView: UIView?

    private func ensureContainer() -> UIView? {
        if let existing = containerView, existing.window != nil {
            return existing
        }
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
        guard let window = keyWindow else { return nil }
        let host = UIView(frame: window.bounds)
        host.isUserInteractionEnabled = false
        host.alpha = 0.01
        host.backgroundColor = .clear
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.insertSubview(host, at: 0)
        containerView = host
        return host
    }

    func attachIfNeeded(_ webView: WKWebView) {
        guard webView.window == nil, let host = ensureContainer() else { return }
        let width = max(host.bounds.width, 390)
        let height = max(host.bounds.height, 844)
        webView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.addSubview(webView)
    }

    func detachIfOwned(_ webView: WKWebView) {
        guard let host = containerView, webView.superview === host else { return }
        webView.removeFromSuperview()
    }
}

/// Bridges logged-in standalone Web Shell agents into local multi-agent Collaboration Rooms
/// by driving their live `WKWebView` composer & streaming DOM replies back to SwiftUI.
@MainActor
public final class WebRoomDOMBridge {
    public static let shared = WebRoomDOMBridge()

    private init() {}

    public func sendAndStream(
        bot: SyncedBot,
        prompt: String,
        timeoutSeconds: TimeInterval = 90,
        onPartialText: @escaping @Sendable (String) async -> Void
    ) async throws -> LocalRoomMemberReply {
        let displayName = BotDisplayName.dedupe(bot.name)
        let adapter = WebRoomDOMAdapter.adapter(for: bot.platformId)
        let rawUrl = bot.standaloneUrl ?? bot.platformId.defaultHomeUrl
        let url = URL(string: rawUrl) ?? WebSiteProfile.profile(for: bot.platformId).homeURL

        let session = WebBotSessionPool.shared.session(
            for: bot.id,
            platform: bot.platformId,
            initialUrl: url
        )
        WebBotSessionPool.shared.beginRoomUse(botId: bot.id)
        WebRoomOffscreenHost.shared.attachIfNeeded(session.webView)
        defer {
            WebRoomOffscreenHost.shared.detachIfOwned(session.webView)
            WebBotSessionPool.shared.endRoomUse(botId: bot.id)
        }

        // Wait up to 15s for initial load & composer mount
        let readyDeadline = Date().addingTimeInterval(15)
        var beforeCount = 0
        var beforeLastText = ""
        var composerReady = false

        while Date() < readyDeadline {
            try Task.checkCancellation()
            if !session.isLoading {
                if let snap = await evaluateJSON(WebRoomDOMScripts.snapshotScript(adapter: adapter), in: session.webView) {
                    if (snap["needsSignIn"] as? Bool) == true {
                        throw WebRoomDOMError.notSignedIn(displayName)
                    }
                    if (snap["ready"] as? Bool) == true {
                        beforeCount = snap["count"] as? Int ?? 0
                        beforeLastText = snap["lastText"] as? String ?? ""
                        composerReady = true
                        break
                    }
                }
            }
            try await Task.sleep(nanoseconds: 400_000_000)
        }

        guard composerReady else {
            throw WebRoomDOMError.composerNotFound(displayName)
        }

        guard let submitRes = await evaluateJSON(
            WebRoomDOMScripts.submitScript(adapter: adapter, prompt: prompt),
            in: session.webView
        ), (submitRes["ok"] as? Bool) == true else {
            let reason = "composer_unavailable"
            throw WebRoomDOMError.submitFailed(displayName, reason)
        }

        // Allow brief moment for submit click + request dispatch
        try await Task.sleep(nanoseconds: 450_000_000)

        let deadline = Date().addingTimeInterval(max(15, timeoutSeconds))
        var stabilizer = WebRoomReplyStabilizer(requiredStableTicks: 5)

        while Date() < deadline {
            if Task.isCancelled {
                _ = try? await session.webView.evaluateJavaScript(WebRoomDOMScripts.stopGenerationScript(adapter: adapter))
                throw CancellationError()
            }

            if let poll = await evaluateJSON(
                WebRoomDOMScripts.pollReplyScript(
                    adapter: adapter,
                    beforeCount: beforeCount,
                    beforeLastText: beforeLastText
                ),
                in: session.webView
            ) {
                let hasNewReply = poll["hasNewReply"] as? Bool ?? false
                let text = poll["text"] as? String ?? ""
                let isStreaming = poll["isStreaming"] as? Bool ?? false

                switch stabilizer.observe(
                    text: text,
                    sentPrompt: prompt,
                    isStreaming: isStreaming,
                    hasNewReply: hasNewReply
                ) {
                case .waiting:
                    break
                case .streaming(let partial):
                    await onPartialText(partial)
                case .settled(let finalText):
                    return LocalRoomMemberReply(text: finalText, media: [], updatedSessionId: nil)
                }
            }

            do {
                try await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                _ = try? await session.webView.evaluateJavaScript(WebRoomDOMScripts.stopGenerationScript(adapter: adapter))
                throw CancellationError()
            }
        }

        if !stabilizer.lastText.isEmpty {
            return LocalRoomMemberReply(text: stabilizer.lastText, media: [], updatedSessionId: nil)
        }
        throw WebRoomDOMError.timedOut(displayName)
    }

    private func evaluateJSON(_ script: String, in webView: WKWebView) async -> [String: Any]? {
        guard let raw = try? await webView.evaluateJavaScript(script) as? String,
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return dict
    }
}
