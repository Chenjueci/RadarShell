import UIKit
import WebKit

/// 全屏雷达外壳：把 PC 上 ValRadar 面板（run.py 的 8787 端口）装进 iPhone/iPad。
///
/// 行为：
/// - 横屏锁定、屏幕常亮、状态栏隐藏
/// - 地址栏可改，地址写入 UserDefaults，下次启动自动连上次的地址
/// - 失败后指数退避重连（1.5s → 2.5s → 4s → 6s → 8s 封顶）
/// - 连上后每 5 秒心跳探测，PC 关掉/换 IP 时自动回到重连流程
/// - 双击顶栏进/出全屏；全屏时点顶部一条窄区域可召回工具栏
/// - 只允许 http/https/about/data/blob 导航，其它 scheme 一律拦下
final class RadarViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UITextFieldDelegate {

    // MARK: - 连接状态

    private enum LinkState {
        case idle
        case connecting
        case connected
        case failed
    }

    // MARK: - 视图

    private let web: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isOpaque = false
        v.backgroundColor = .black
        v.scrollView.isScrollEnabled = false
        v.scrollView.bounces = false
        v.scrollView.contentInsetAdjustmentBehavior = .never
        v.allowsLinkPreview = false
        return v
    }()

    private let topBar = UIView()
    private let field = UITextField()
    private let goButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let hintLabel = UILabel()

    private lazy var hotZone: UIButton = {
        let b = UIButton(type: .custom)
        b.backgroundColor = .clear
        b.addTarget(self, action: #selector(toggleChrome), for: .touchUpInside)
        b.isHidden = true
        return b
    }()

    private let accent = UIColor(red: 0.31, green: 0.66, blue: 1, alpha: 1)
    private let okColor = UIColor(red: 0.35, green: 0.82, blue: 0.48, alpha: 1)
    private let warnColor = UIColor(red: 1.0, green: 0.55, blue: 0.35, alpha: 1)
    private let defaultsKey = "radar_url"

    // MARK: - 运行时状态

    private var state: LinkState = .idle
    private var retryTimer: Timer?
    private var heartbeatTimer: Timer?
    private var retryCount = 0
    private var lastURL: URL?
    private var chromeVisible = true

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.03, alpha: 1)

        web.navigationDelegate = self
        web.uiDelegate = self

        topBar.backgroundColor = UIColor(white: 0.10, alpha: 1)

        statusLabel.font = UIFont.systemFont(ofSize: 11)
        statusLabel.textAlignment = .right
        statusLabel.textColor = UIColor(white: 0.55, alpha: 1)
        statusLabel.text = "待连接"

        field.borderStyle = .none
        field.backgroundColor = UIColor(white: 0.18, alpha: 1)
        field.layer.cornerRadius = 6
        field.textColor = .white
        field.tintColor = accent
        field.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.keyboardType = .URL
        field.returnKeyType = .go
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        field.leftViewMode = .always
        field.attributedPlaceholder = NSAttributedString(
            string: "http://192.168.1.20:8787/?token=123456",
            attributes: [.foregroundColor: UIColor(white: 0.55, alpha: 1)]
        )

        configure(goButton, title: "连接")
        goButton.addTarget(self, action: #selector(connectTapped), for: .touchUpInside)
        configure(reloadButton, title: "重载")
        reloadButton.addTarget(self, action: #selector(reloadTapped), for: .touchUpInside)

        hintLabel.backgroundColor = UIColor(white: 0, alpha: 0.62)
        hintLabel.textColor = UIColor(white: 0.92, alpha: 1)
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.numberOfLines = 2
        hintLabel.textAlignment = .center
        hintLabel.layer.cornerRadius = 10
        hintLabel.layer.masksToBounds = true
        hintLabel.isHidden = true

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleChrome))
        doubleTap.numberOfTapsRequired = 2
        topBar.addGestureRecognizer(doubleTap)

        view.addSubview(web)
        view.addSubview(topBar)
        [field, statusLabel, reloadButton, goButton].forEach { topBar.addSubview($0) }
        view.addSubview(hintLabel)
        view.addSubview(hotZone)

        connectFromDefaults()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    deinit {
        retryTimer?.invalidate()
        heartbeatTimer?.invalidate()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }

    // MARK: - 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let h = view.bounds.height
        let safe = view.safeAreaInsets
        let barHeight: CGFloat = chromeVisible ? 44 : 0

        topBar.frame = CGRect(x: 0, y: 0, width: w, height: safe.top + barHeight)

        let btnH: CGFloat = 30
        let btnY = safe.top + 7

        if chromeVisible {
            goButton.frame = CGRect(x: w - safe.right - 10 - 62, y: btnY, width: 62, height: btnH)
            reloadButton.frame = CGRect(x: goButton.frame.minX - 8 - 58, y: btnY, width: 58, height: btnH)

            statusLabel.sizeToFit()
            let statusW = min(104, max(44, statusLabel.bounds.width + 2))
            statusLabel.frame = CGRect(
                x: reloadButton.frame.minX - 10 - statusW,
                y: btnY + (btnH - statusLabel.bounds.height) / 2,
                width: statusW,
                height: statusLabel.bounds.height
            )

            let leftEdge = safe.left + 10
            let fieldRight = statusLabel.frame.minX - 8
            field.frame = CGRect(x: leftEdge, y: btnY, width: max(80, fieldRight - leftEdge), height: btnH)
        } else {
            field.frame = .zero
            statusLabel.frame = .zero
            reloadButton.frame = .zero
            goButton.frame = .zero
        }

        web.frame = CGRect(
            x: 0,
            y: topBar.frame.maxY,
            width: w,
            height: max(0, h - topBar.frame.maxY)
        )

        // 全屏时顶部留一条透明热区，点一下召回工具栏
        hotZone.frame = CGRect(x: 0, y: 0, width: w, height: max(24, safe.top))

        let hintMaxW = min(w - 32, 340)
        let hintFit = hintLabel.sizeThatFits(CGSize(width: hintMaxW, height: 44))
        let hintW = min(hintMaxW, max(200, hintFit.width + 28))
        hintLabel.frame = CGRect(x: (w - hintW) / 2, y: h * 0.5 - 22, width: hintW, height: 44)
    }

    private func configure(_ button: UIButton, title: String) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(accent, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        button.backgroundColor = UIColor(white: 0.2, alpha: 1)
        button.layer.cornerRadius = 6
    }

    // MARK: - 状态与提示

    private func setState(_ newState: LinkState, retryIn: TimeInterval? = nil, detail: String? = nil) {
        state = newState
        switch newState {
        case .idle:
            statusLabel.text = "待连接"
            statusLabel.textColor = UIColor(white: 0.55, alpha: 1)
            hideHint()
        case .connecting:
            statusLabel.text = "连接中…"
            statusLabel.textColor = UIColor(white: 0.82, alpha: 1)
        case .connected:
            statusLabel.text = "已连接"
            statusLabel.textColor = okColor
            hideHint()
        case .failed:
            statusLabel.text = "重试 #\(retryCount)"
            statusLabel.textColor = warnColor
            var message = detail ?? "连接失败"
            if let seconds = retryIn {
                message += "\n\(secondsText(seconds)) 秒后自动重试"
            }
            showHint(message)
        }
        view.setNeedsLayout()
    }

    private func secondsText(_ value: TimeInterval) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }

    private func showHint(_ text: String) {
        hintLabel.text = text
        hintLabel.isHidden = false
        view.setNeedsLayout()
    }

    private func hideHint() {
        hintLabel.isHidden = true
    }

    // MARK: - 连接

    /// 把用户输入补成合法 URL：补 scheme、校验 scheme/host、路径补 "/"
    private func normalize(_ raw: String?) -> URL? {
        var text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = "http://192.168.1.20:8787/" }
        if !text.contains("://") { text = "http://" + text }
        guard var comps = URLComponents(string: text) else { return nil }
        guard let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard let host = comps.host, !host.isEmpty else { return nil }
        if comps.path.isEmpty { comps.path = "/" }
        return comps.url
    }

    private func connectFromDefaults() {
        let saved = UserDefaults.standard.string(forKey: defaultsKey) ?? "http://192.168.1.20:8787/"
        guard let url = normalize(saved) else {
            setState(.failed, detail: "保存的地址不合法，请手动输入")
            return
        }
        field.text = url.absoluteString
        retryCount = 0
        load(url)
    }

    @objc private func connectTapped() {
        guard let url = normalize(field.text) else {
            setState(.failed, detail: "地址不合法\n示例 http://192.168.1.20:8787/?token=123456")
            field.becomeFirstResponder()
            return
        }
        field.text = url.absoluteString
        UserDefaults.standard.set(url.absoluteString, forKey: defaultsKey)
        field.resignFirstResponder()
        retryCount = 0
        load(url)
    }

    @objc private func reloadTapped() {
        if let url = lastURL {
            load(url)
        } else {
            connectTapped()
        }
    }

    private func load(_ url: URL) {
        lastURL = url
        retryTimer?.invalidate()
        retryTimer = nil
        stopHeartbeat()
        setState(.connecting)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        web.load(request)
    }

    // MARK: - 重试 / 心跳

    private func backoffDelay() -> TimeInterval {
        switch retryCount {
        case 1: return 1.5
        case 2: return 2.5
        case 3: return 4
        case 4: return 6
        default: return 8
        }
    }

    private func scheduleRetry(detail: String?) {
        retryTimer?.invalidate()
        retryTimer = nil
        stopHeartbeat()
        retryCount += 1
        let delay = backoffDelay()
        setState(.failed, retryIn: delay, detail: detail)

        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if self.web.isLoading {
                self.scheduleRetry(detail: "加载超时")
                return
            }
            if let url = self.lastURL {
                self.load(url)
            } else {
                self.connectTapped()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    /// 页面稳定后每 5 秒求值一次，PC 关掉时 evaluateJavaScript 会报错 → 进入重连
    private func startHeartbeat() {
        stopHeartbeat()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.web.evaluateJavaScript("1") { [weak self] _, error in
                guard let self = self, error != nil else { return }
                self.scheduleRetry(detail: "心跳超时，连接可能已断开")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func handleFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return // Frame load interrupted：导航被新请求打断，不算故障
        }
        scheduleRetry(detail: nsError.localizedDescription)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        setState(.connecting)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        retryCount = 0
        setState(.connected)
        startHeartbeat()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        scheduleRetry(detail: "网页进程被系统回收，正在重新加载")
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel)
            return
        }
        let allowed: Set<String> = ["http", "https", "about", "data", "blob"]
        decisionHandler(allowed.contains(scheme) ? .allow : .cancel)
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    // MARK: - UITextFieldDelegate

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        connectTapped()
        return true
    }

    // MARK: - 顶栏显隐

    @objc private func toggleChrome() {
        chromeVisible.toggle()
        hotZone.isHidden = chromeVisible
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) {
            self.topBar.alpha = self.chromeVisible ? 1 : 0
            self.view.layoutIfNeeded()
        }
    }
}