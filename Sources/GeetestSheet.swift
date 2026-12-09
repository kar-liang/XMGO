import SwiftUI
import WebKit

/// GeeTest v4 sheet ported from upstream `lib/pages/geetest_dialog.dart`
/// (juzinailao/XMGO @ 3a28338; the dialog structure itself is adapted in
/// upstream from PiliPlus, GPL-3.0-only there / AGPL here).
///
/// What is ported 1:1:
/// - The HTML document, byte-for-byte except the JS bridge call (below):
///   same CSP, same gt4.js loader (`https://static.geetest.com/v4/gt4.js`),
///   same initGeetest4 config ({product: 'bind', language: 'zho',
///   protocol: 'https://'}), same onReady/onSuccess/onError/onClose flow,
///   auto-show on ready, result assembled as {captcha_id} + the four
///   getValidate() fields.
/// - Result validation (`_parseGeetestResult`): exactly the five fields,
///   each a printable-ASCII string of 1...8192 chars, captcha_id pinned.
/// - The 45-second load timeout, the one-shot nonce binding every bridge
///   message to this challenge instance, main-frame navigation restricted
///   to the local document, no new windows, no downloads, an ephemeral
///   (incognito-equivalent) data store that never sees app credentials.
///
/// Bridge adaptation (the only functional change): upstream posts through
/// flutter_inappwebview's callHandler('xmlyCaptcha', nonce, kind, value);
/// here the page posts `window.webkit.messageHandlers.xmlyCaptcha` a
/// dictionary {nonce, kind, value} with identical payload semantics.
///
/// UNCERTAIN — needs on-device verification (see README):
/// 1. WKWebView cannot intercept subresource requests, so upstream's
///    per-resource allowlist (https, port 443, *.geetest.com /
///    *.geevisit.com / *.gsensebot.com, everything else 403) is NOT
///    replicated at the network layer. The ported CSP inside the document
///    restricts script/connect/img/style/font/frame sources to the same
///    hosts, which is the enforcement available in WKWebView; main-frame
///    navigation away from the local document is still cancelled.
/// 2. Upstream iOS loads the document with loadData(baseUrl: about:blank)
///    and its handler compares the controller URL against "about:blank".
///    This port uses loadHTMLString(_:baseURL: about:blank); WKWebView's
///    `url` afterwards is expected to read "about:blank" but may be nil —
///    the handler accepts nil or "about:blank" and relies on the nonce +
///    our own HTML being the only content in this web view. If the real
///    device shows a different URL, tighten this check there.
/// 3. The platform-ready gate: upstream waits for the flutter bridge
///    object before loading gt4.js; the WK message handler is available
///    synchronously, so the page loads the script immediately when
///    `window.webkit.messageHandlers.xmlyCaptcha` exists.

// MARK: - Result validation (upstream _parseGeetestResult)

enum GeetestValidator {
    static let fields = LoginService.geetestFields

    /// Returns the five-field result dictionary, or nil when invalid.
    /// [\\x21-\\x7e] in Dart == [!-~] here.
    static func parse(_ raw: [String: Any], captchaId: String) -> [String: String]? {
        guard raw.count == fields.count else { return nil }
        var out: [String: String] = [:]
        for key in fields {
            guard let value = raw[key] as? String,
                  xmlyFullMatch(value, pattern: #"^[!-~]{1,8192}$"#)
            else { return nil }
            out[key] = value
        }
        guard out["captcha_id"] == captchaId else { return nil }
        return out
    }
}

// MARK: - Sheet

struct GeetestSheet: View {
    let captchaId: String
    /// Called exactly once: with the five validated fields on success,
    /// with nil when the user closes or the challenge is invalidated.
    var onComplete: ([String: String]?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var errorText: String?
    @State private var ready = false
    @State private var finished = false
    @State private var timeoutTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ZStack {
                if errorText == nil {
                    GeetestWebView(
                        captchaId: captchaId,
                        onReady: {
                            ready = true
                            timeoutTask?.cancel()
                        },
                        onSuccess: { result in finish(result) },
                        onError: { message in
                            if !finished { errorText = message }
                        },
                        onClose: { finish(nil) }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
                if let errorText {
                    ContentUnavailableView {
                        Label("安全验证", systemImage: "exclamationmark.shield")
                    } description: {
                        Text(errorText)
                    }
                } else if !ready {
                    ProgressView("正在加载安全验证…")
                        .padding(12)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .navigationTitle("安全验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { finish(nil) }
                }
            }
            .interactiveDismissDisabled(true)
        }
        .task {
            // Upstream starts its 45 s timer once the web view is ready to
            // be created; starting it on appear is the close equivalent.
            let task = Task {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if !Task.isCancelled && !ready && !finished {
                    errorText = "安全验证加载超时，请关闭后重试。"
                }
            }
            timeoutTask = task
        }
        .onDisappear {
            timeoutTask?.cancel()
            if !finished {
                finished = true
                onComplete(nil)
            }
        }
    }

    private func finish(_ result: [String: String]?) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        onComplete(result)
        dismiss()
    }
}

// MARK: - Web view

private struct GeetestWebView: UIViewRepresentable {
    let captchaId: String
    var onReady: () -> Void
    var onSuccess: ([String: String]) -> Void
    var onError: (String) -> Void
    var onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let contentController = WKUserContentController()
        contentController.add(coordinator, name: "xmlyCaptcha")
        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.defaultWebpagePreferences = preferences
        // Incognito equivalent: a fresh non-persistent profile per
        // challenge; it never receives application credentials.
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.isInspectable = false
        coordinator.attach(webView)
        webView.loadHTMLString(coordinator.html(),
                               baseURL: URL(string: "about:blank"))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController
            .removeScriptMessageHandler(forName: "xmlyCaptcha")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let parent: GeetestWebView
        /// base64 (URL-safe alphabet, Dart base64UrlEncode keeps padding)
        /// of 32 secure-random bytes; binds bridge messages to this run.
        private let nonce: String
        private var accepting = true
        private var finished = false
        private weak var webView: WKWebView?

        init(parent: GeetestWebView) {
            self.parent = parent
            var generator = SystemRandomNumberGenerator()
            let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }
            self.nonce = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
            super.init()
        }

        func attach(_ webView: WKWebView) {
            self.webView = webView
        }

        // MARK: HTML (upstream _html, bridge call adapted)

        func html() -> String {
            let id = Self.jsonEncoded(parent.captchaId)
            let nonce = Self.jsonEncoded(nonce)
            return """
            <!doctype html><html><head>
            <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta name="referrer" content="no-referrer">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://*.geetest.com https://*.geevisit.com https://*.gsensebot.com; connect-src https://*.geetest.com https://*.geevisit.com https://*.gsensebot.com; img-src data: blob: https://*.geetest.com https://*.geevisit.com https://*.gsensebot.com; style-src 'unsafe-inline' https://*.geetest.com; font-src data: https://*.geetest.com; frame-src https://*.geetest.com https://*.geevisit.com https://*.gsensebot.com; object-src 'none'; base-uri 'none'; form-action 'none'">
            <title>XMPlus 安全验证</title>
            <style>body{font:16px sans-serif;text-align:center;padding:20px}button{font:inherit;padding:12px}</style>
            </head><body><p id="status">正在加载安全验证…</p><button id="verify" hidden>开始验证</button>
            <script>
            (() => {
              const nonce=\(nonce);
              const emit=(kind,value)=>{if(window===window.top) window.webkit.messageHandlers.xmlyCaptcha.postMessage({nonce:nonce,kind:kind,value:value});};
              const fail=()=>{document.getElementById('status').textContent='安全验证加载失败，请关闭后重试';emit('error',null);};
              const start=()=>{
                if(typeof initGeetest4!=='function'){fail();return;}
                initGeetest4({captchaId:\(id),product:'bind',language:'zho',protocol:'https://',onError:fail,offlineCb:fail},captcha=>{
                  captcha.onReady(()=>{
                    document.getElementById('status').textContent='请完成安全验证';
                    const button=document.getElementById('verify');button.hidden=false;
                    button.onclick=()=>captcha.showCaptcha();emit('ready',null);
                    captcha.showCaptcha();
                  }).onSuccess(()=>{
                    const v=captcha.getValidate();
                    if(!v){fail();return;}
                    const out={captcha_id:\(id)};
                    ['lot_number','pass_token','gen_time','captcha_output'].forEach(k=>out[k]=v[k]);
                    emit('success',out);
                  }).onError(fail).onClose(()=>emit('close',null));
                });
              };
              const load=()=>{const script=document.createElement('script');script.src='https://static.geetest.com/v4/gt4.js';script.onload=start;script.onerror=fail;document.head.appendChild(script);};
              if(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.xmlyCaptcha){load();}
              else{fail();}
            })();
            </script></body></html>
            """
        }

        private static func jsonEncoded(_ value: String) -> String {
            let data = try! JSONEncoder().encode(value)
            return String(data: data, encoding: .utf8) ?? "\"\""
        }

        // MARK: Bridge (upstream xmlyCaptcha handler)

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard accepting, !finished,
                  message.name == "xmlyCaptcha",
                  let body = message.body as? [String: Any],
                  (body["nonce"] as? String) == nonce,
                  let kind = body["kind"] as? String
            else { return }
            // UNCERTAIN (see header note 2): upstream requires the
            // controller URL to equal the local document URL exactly.
            if let url = webView?.url?.absoluteString,
               url != "about:blank" {
                return
            }
            switch kind {
            case "ready":
                parent.onReady()
            case "success":
                guard let raw = body["value"] as? [String: Any],
                      let result = GeetestValidator.parse(raw, captchaId: parent.captchaId)
                else {
                    fail("安全验证结果无效，请关闭后重新验证。")
                    return
                }
                finished = true
                accepting = false
                parent.onSuccess(result)
            case "error":
                // Upstream's message also mentions a Cookie-import
                // fallback this rewrite does not offer; dropped.
                fail("安全验证未完成，请关闭后重试。")
            case "close":
                finished = true
                accepting = false
                parent.onClose()
            default:
                break
            }
        }

        private func fail(_ message: String) {
            accepting = false
            parent.onError(message)
        }

        // MARK: Navigation policy (upstream shouldOverrideUrlLoading)

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if isMainFrame,
               navigationAction.request.url?.absoluteString != "about:blank" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        /// No multiple windows / no window.open (upstream onCreateWindow
        /// returns false).
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!) {
            if !finished { fail("安全验证加载失败，请关闭后重试。") }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!) {
            if !finished { fail("安全验证加载失败，请关闭后重试。") }
        }
    }
}
