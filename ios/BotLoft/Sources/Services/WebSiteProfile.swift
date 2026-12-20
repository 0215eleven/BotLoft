import Foundation

/// Per-platform native-shell configuration for Web-First AI agents.
/// Keeps CSS de-chroming strictly conservative (hiding only app-install banners, marketing upsells,
/// and overscroll bounce) while NEVER touching site message inputs, model pickers, or main chat regions.
public struct WebSiteProfile: Equatable, Sendable {
    public let platformId: PlatformId
    public let homeURL: URL
    public let newChatURL: URL
    /// Optional site-specific CSS rules applied when "Site Polish" is enabled.
    public let customCSS: String
    /// Host suffixes that represent transient OAuth / SSO pages which should not overwrite `lastVisitedURL`.
    public let transientAuthHosts: [String]

    public init(
        platformId: PlatformId,
        homeURL: URL,
        newChatURL: URL,
        customCSS: String,
        transientAuthHosts: [String] = []
    ) {
        self.platformId = platformId
        self.homeURL = homeURL
        self.newChatURL = newChatURL
        self.customCSS = customCSS
        self.transientAuthHosts = transientAuthHosts
    }

    public static let defaultTransientAuthHosts: [String] = [
        "accounts.google.com",
        "auth0.com",
        "auth.openai.com",
        "login.microsoftonline.com",
        "appleid.apple.com",
        "accounts.x.ai",
        "github.com",
        "challenges.cloudflare.com"
    ]

    /// Returns the tuned site profile for `platform`.
    /// Hark (`app.hark.com`) receives first-class polish as the primary daily-driver web agent.
    public static func profile(for platform: PlatformId) -> WebSiteProfile {
        let fallback = URL(string: "https://app.hark.com")!
        let home = URL(string: platform.defaultHomeUrl) ?? fallback

        switch platform {
        case .hark:
            return WebSiteProfile(
                platformId: .hark,
                homeURL: home,
                newChatURL: URL(string: "https://app.hark.com")!,
                customCSS: """
                /* Hark (app.hark.com) native-shell polish: zero overscroll bounce, hide install/promo banners */
                html, body {
                  overscroll-behavior: none !important;
                  -webkit-font-smoothing: antialiased;
                }
                [class*="install-banner" i],
                [class*="app-banner" i],
                [class*="download-app" i],
                [data-testid*="install-banner" i],
                [data-testid*="app-banner" i] {
                  display: none !important;
                }
                button:focus:not(:focus-visible),
                a:focus:not(:focus-visible) {
                  outline: none !important;
                }
                """,
                transientAuthHosts: defaultTransientAuthHosts
            )

        case .metaMuse:
            return WebSiteProfile(
                platformId: .metaMuse,
                homeURL: home,
                newChatURL: URL(string: "https://muse.ai")!,
                customCSS: """
                html, body {
                  overscroll-behavior: none !important;
                  -webkit-font-smoothing: antialiased;
                }
                [class*="app-banner" i],
                [class*="download-banner" i],
                [data-testid*="app-upsell" i] {
                  display: none !important;
                }
                """,
                transientAuthHosts: defaultTransientAuthHosts + ["www.facebook.com", "m.facebook.com", "auth.meta.com"]
            )

        case .geminiWeb, .geminiOAuth:
            return WebSiteProfile(
                platformId: platform,
                homeURL: home,
                newChatURL: URL(string: "https://gemini.google.com/app")!,
                customCSS: """
                html, body {
                  overscroll-behavior: none !important;
                }
                mobile-promo-banner,
                [class*="app-promo" i],
                [class*="upsell-banner" i],
                [aria-label*="Get the Gemini app" i] {
                  display: none !important;
                }
                """,
                transientAuthHosts: defaultTransientAuthHosts
            )

        case .dot:
            return WebSiteProfile(
                platformId: .dot,
                homeURL: home,
                newChatURL: URL(string: "https://chatgpt.com/dots")!,
                customCSS: """
                html, body {
                  overscroll-behavior: none !important;
                }
                [data-testid="mobile-app-upsell"],
                [data-testid="get-app-banner"],
                [class*="app-upsell" i] {
                  display: none !important;
                }
                """,
                transientAuthHosts: defaultTransientAuthHosts
            )

        case .grok:
            return WebSiteProfile(
                platformId: .grok,
                homeURL: home,
                newChatURL: URL(string: "https://grok.com")!,
                customCSS: """
                html, body {
                  overscroll-behavior: none !important;
                }
                [data-testid*="app-banner" i],
                [class*="install-app" i],
                [class*="open-in-app" i] {
                  display: none !important;
                }
                """,
                transientAuthHosts: defaultTransientAuthHosts
            )

        case .antigravity, .cue, .hermes, .orca:
            return WebSiteProfile(
                platformId: platform,
                homeURL: home,
                newChatURL: home,
                customCSS: """
                html, body {
                  overscroll-behavior: none !important;
                }
                [class*="app-banner" i],
                [class*="download-banner" i] {
                  display: none !important;
                }
                """,
                transientAuthHosts: defaultTransientAuthHosts
            )
        }
    }

    /// Returns `true` when `url` is safe to persist as the bot's last visited conversation URL
    /// (same scheme, non-empty host, and not a transient OAuth / challenge redirect).
    public func shouldPersistVisitedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        for blocked in transientAuthHosts {
            let clean = blocked.lowercased()
            if host == clean || host.hasSuffix(".\(clean)") {
                return false
            }
        }
        let lowerPath = url.path.lowercased()
        if lowerPath.contains("/oauth") || lowerPath.contains("/auth/callback") || lowerPath.contains("/sso") {
            return false
        }
        return true
    }

    /// Builds the injected document-end script for native feel:
    /// - Locks viewport against accidental zoom / double-tap zoom
    /// - Removes tap highlight and long-press callout on non-editable controls
    /// - Applies conservative site-specific CSS (togglable at runtime via `window.__botloftSetPolish`)
    /// - Samples top/bottom background edge colors and page title back to Swift via `botloftPage`
    public func buildNativeShellScript(sitePolishEnabled: Bool = true) -> String {
        let escapedCSS = Self.jsStringLiteral(customCSS)
        let polishFlag = sitePolishEnabled ? "true" : "false"
        return """
        (function () {
          var vp = document.querySelector('meta[name=viewport]');
          var original = vp ? (vp.getAttribute('content') || '') : '';
          if (!vp) { vp = document.createElement('meta'); vp.name = 'viewport'; document.head.appendChild(vp); }
          var parts = original.split(',').map(function (s) { return s.trim(); })
            .filter(function (s) { return s && !/^(maximum-scale|minimum-scale|user-scalable|viewport-fit)\\b/i.test(s); });
          if (!parts.some(function (s) { return /^width/i.test(s); })) parts.unshift('width=device-width');
          if (!parts.some(function (s) { return /^initial-scale/i.test(s); })) parts.push('initial-scale=1');
          parts.push('maximum-scale=1', 'minimum-scale=1', 'user-scalable=no');
          vp.setAttribute('content', parts.join(', '));

          if (!document.getElementById('botloft-native-base-style')) {
            var baseSt = document.createElement('style');
            baseSt.id = 'botloft-native-base-style';
            baseSt.textContent = 'html{-webkit-text-size-adjust:100%;touch-action:manipulation;overscroll-behavior-x:none}' +
              '*{-webkit-tap-highlight-color:rgba(0,0,0,0)}' +
              'a,img,button,[role=button]{-webkit-touch-callout:none}' +
              'input,textarea,[contenteditable],[contenteditable] *{-webkit-touch-callout:default;-webkit-user-select:text;user-select:text}';
            document.head.appendChild(baseSt);
          }

          var siteCSS = \(escapedCSS);
          function applyPolish(enabled) {
            var el = document.getElementById('botloft-site-polish-style');
            if (enabled && siteCSS) {
              if (!el) {
                el = document.createElement('style');
                el.id = 'botloft-site-polish-style';
                document.head.appendChild(el);
              }
              el.textContent = siteCSS;
            } else if (el) {
              el.remove();
            }
          }
          window.__botloftSetPolish = applyPolish;
          applyPolish(\(polishFlag));

          function bg(el) {
            while (el) {
              var c = getComputedStyle(el).backgroundColor;
              if (c && c !== 'transparent' && !/rgba\\(.*,\\s*0\\)$/.test(c)) return c;
              el = el.parentElement;
            }
            return getComputedStyle(document.body).backgroundColor || '';
          }
          function report() {
            try {
              var w = window.innerWidth, h = window.innerHeight;
              window.webkit.messageHandlers.botloftPage.postMessage({
                top: bg(document.elementFromPoint(w / 2, 2)),
                bottom: bg(document.elementFromPoint(w / 2, Math.max(2, h - 2))),
                title: document.title || ''
              });
            } catch (e) {}
          }
          window.__botloftReport = report;
          report();
          setTimeout(report, 600);
          setTimeout(report, 2000);
          if (!window.__botloftThemeObserver) {
            window.__botloftThemeObserver = new MutationObserver(function () {
              clearTimeout(window.__blr);
              window.__blr = setTimeout(report, 350);
            });
            window.__botloftThemeObserver.observe(document.documentElement, {
              attributes: true,
              attributeFilter: ['class', 'style', 'data-theme']
            });
          }
        })();
        """
    }

    private static func jsStringLiteral(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}

/// Pure, deterministic planner for smart WebView prewarming and LRU memory eviction.
public enum WebPoolPlanner {
    /// Maximum background WebViews to warm up after launch (keeps iOS memory footprint lean).
    public static let maxBackgroundPrewarmCount = 2
    /// Maximum live WKWebView instances kept simultaneously in memory before LRU eviction.
    public static let maxActiveWebViews = 4

    /// Picks up to `maxCount` background standalone web bots to prewarm after app launch.
    /// Priority order: Hark (primary daily driver) -> pinned bots -> remaining web bots,
    /// always excluding `activeBotId` (which is already mounted and loading).
    public static func prewarmCandidates(
        bots: [SyncedBot],
        activeBotId: String?,
        lastOpenedBotId: String?,
        maxCount: Int = maxBackgroundPrewarmCount
    ) -> [SyncedBot] {
        guard maxCount > 0 else { return [] }
        let webBots = bots.filter { $0.isStandaloneWeb && $0.id != activeBotId }
        guard !webBots.isEmpty else { return [] }

        let ranked = webBots.sorted { lhs, rhs in
            let lScore = priorityScore(bot: lhs, lastOpenedBotId: lastOpenedBotId)
            let rScore = priorityScore(bot: rhs, lastOpenedBotId: lastOpenedBotId)
            if lScore != rScore { return lScore > rScore }
            return lhs.id < rhs.id
        }
        return Array(ranked.prefix(maxCount))
    }

    private static func priorityScore(bot: SyncedBot, lastOpenedBotId: String?) -> Int {
        var score = 0
        if bot.id == lastOpenedBotId { score += 100 }
        if bot.platformId == .hark { score += 50 }
        if bot.pinned == true { score += 20 }
        return score
    }

    /// Returns the bot IDs that should be evicted from the live WKWebView pool when capacity is exceeded.
    /// `accessOrder` is oldest-first (`first` = least recently used, `last` = most recently used).
    /// Never evicts `activeBotId`.
    public static func lruEvictionIds(
        accessOrder: [String],
        activeBotId: String?,
        maxActive: Int = maxActiveWebViews
    ) -> [String] {
        guard maxActive > 0, accessOrder.count > maxActive else { return [] }
        var overflow = accessOrder.count - maxActive
        var victims: [String] = []
        for botId in accessOrder {
            if overflow <= 0 { break }
            if botId == activeBotId { continue }
            victims.append(botId)
            overflow -= 1
        }
        return victims
    }
}
