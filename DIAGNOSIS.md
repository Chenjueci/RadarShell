# RadarShell 原包体检报告

对上传的 `RadarShell-ios-shell.zip`（8.2 KB，7 个文件）做的逐行审查。
结论先说：**工程骨架是对的，能在 macOS/CI 上编出 IPA；但“断线自动重试”这条主卖点
在原代码里实际上不成立，另外有几处布局重叠、ATS 过宽和打包脚本的坑。**

下面行号对应原始文件（未改动版本）。

---

## 一、致命问题：自动重连是失效的

原 `Sources/RadarViewController.swift`：

```swift
 123  private func scheduleRetry() {
 124      retryTimer?.invalidate()
 125      retryTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
 126          guard let self = self else { return }
 127          if self.web.isLoading { return }
 128          if let url = self.web.url, url.absoluteString.count > 0 { return }  // 已加载成功
 129          self.connect()
 130      }
 131  }
 ...
 139  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
 140      status("已连接")
 141      retryTimer?.invalidate()
 142      retryTimer = nil
 143  }
```

两个独立缺陷叠加，导致“断线自动重连”几乎必然不工作：

1. **第 128 行判断“成功”的方法不成立。**
   `web.url` 在 `didFailProvisionalNavigation` 之后并不保证为 `nil`——WKWebView 在收到
   首个响应/重定向时就会更新 `url`。一旦它非空，定时器每次都直接 `return`，重试永远不会发生。
   反过来若它一直是 `nil`，则每 3 秒无脑 `connect()`，没有退避、没有次数上限。
2. **第 141 行在连上之后把唯一的定时器销毁了。**
   于是“页面已经显示，PC 后来关机/换 IP”这种最常见的掉线场景，壳完全不知道，
   画面永远停在最后一帧，用户以为还在跑。

另外 `connect()`（104–117）内部又调用 `scheduleRetry()`，而 `scheduleRetry()` 每 3 秒触发
`connect()` 再重排一个 timer，形成「自建自销」的循环；`didFinish` 再把它掐掉。
整条链路没有单一的状态来源，任何一处改动都会让行为不可预测。

**修复方式**：引入显式状态机（idle / connecting / connected / failed）+
指数退避（1.5 / 2.5 / 4 / 6 / 8 秒封顶）+ 5 秒心跳（`evaluateJavaScript("1")` 失败即判定掉线），
连接成功后保持心跳，不再销毁重连能力。

---

## 二、布局：状态文字会压住按钮

```swift
 92  statusLabel.frame = CGRect(x: field.frame.maxX + 8, y: topBar.frame.maxY - 16, width: 100, height: 12)
```

`field.frame.maxX` 已经到 `reloadButton.minX - 10`，再加 8 + 100 必然越过“重载/连接”两个按钮；
而 `topBar` 没有 `clipsToBounds`，文字会直接溢出到 web 画面上。
`y = topBar.maxY - 16` 也让 12pt 高的标签贴在顶栏下沿外 4px，压住网页顶部。

**修复方式**：从右往左固定排布（连接 62 + 间距 8 + 重载 58 + 间距 10 + 状态自适应 ≤104），
地址栏只吃剩余宽度；状态标签垂直居中于 30pt 按钮行。

---

## 三、安全与隐私

| 位置 | 问题 | 处理 |
|---|---|---|
| `Resources/Info.plist:29-32` | `NSAllowsArbitraryLoads = true` 把整个 App 的 ATS 全关了，任何明文 http（包括误输入的公网地址）都放行 | 收敛为 `NSAllowsLocalNetworking`；局域网 IP / `.local` / 无点主机名不受影响，需要公网 http 时手动放开（plist 里留了注释） |
| `RadarViewController.swift:107` | `hasPrefix("http")` 只做前缀判断，`httpfoo://`、`javascript:`、含空格/中文的输入都会进 `URL(string:)` | 改用 `URLComponents` + scheme 白名单（http/https），并在导航代理里只放行 http/https/about/data/blob |
| `RadarViewController.swift:104-117` | 无任何导航 scheme 拦截，面板里出现的 `tel:` / 自定义 scheme 会弹系统确认 | `decidePolicyFor` 统一 cancel |
| 全局 | 地址（含 `?token=`）明文存 UserDefaults，且地址栏可见 | 局域网演示场景可接受；若要更严，可只存 host:port、token 每次输入，或用 Keychain |

---

## 四、功能缺口

1. **`target="_blank"` 链接点了没反应**——没有实现 `WKUIDelegate.createWebViewWith`。
2. **白屏不会自愈**——iPad 内存吃紧时 WKWebView 的 content process 会被回收，
   没有 `webViewWebContentProcessDidTerminate`，画面永久白。
3. **常亮只在 `viewDidLoad` 设一次**——切后台再回来、或被其它 App 抢过 idle 状态后不保证仍然是常亮；
   应在 `viewWillAppear` 设、`viewWillDisappear` 复位。
4. **“重载”读的是输入框当前内容**（`reload()` 直接调 `connect()`），
   用户改了一半地址再点“重载”会去连一个错误地址；应重载“当前已加载的 URL”。
5. **失败提示只有 11pt 小字**，横屏三米外根本看不见；已改为屏幕中央浮层（两行，含第几次重试与倒计时）。
6. **状态栏可能仍显示**——`UIStatusBarHidden` 需要配合 `UIViewControllerBasedStatusBarAppearance = false`。
7. **`CFBundleDevelopmentRegion = zh_CN`** 不是标准写法，应为 `zh-Hans`（否则部分系统语言回退不对）。

---

## 五、打包与 CI

| 位置 | 问题 | 处理 |
|---|---|---|
| `project.yml` | 没有显式 scheme，`xcodebuild -scheme RadarShell` 依赖 Xcode/XcodeGen 自动建共享 scheme，CI 上偶发 “scheme not found” | target 下加 `scheme:` 显式生成 |
| `build_ipa.sh` | 没有 plist 校验，没有 `xcodebuild -list` 预检，编译失败时的日志留在终端里翻不到 | 加 `plutil -lint`、`-list`、`tee build/xcodebuild.log`，并对 `.app`/`Info.plist` 存在性做断言 |
| `.github/workflows/ios.yml:13` | `working-directory: ios-shell` 写死，工程放仓库根时必挂；artifact 路径同样写死 | 增加“定位工程目录”步骤，输出 `dir` 后所有步骤复用 |
| `Resources/` | 没有 App Icon，装到桌面是白图标 | 新增 `Assets.xcassets/AppIcon.appiconset`（1024 单尺寸）+ 生成脚本 |

---

## 六、已交付的修改版做了什么

```
ios-shell-fixed/
├── project.yml                        显式共享 scheme、SUPPORTS_MACCATALYST=NO、AppIcon 绑定
├── Sources/AppDelegate.swift          入口不变，补注释说明无 Scene Manifest 的取舍
├── Sources/RadarViewController.swift  重写：状态机 / 退避重试 / 心跳 / 防重叠布局 / 全屏 / scheme 白名单
├── Resources/Info.plist               ATS 收敛、zh-Hans、状态栏 VC-based=false、本地网络说明
├── Resources/Assets.xcassets/         1024x1024 雷达图标（RGB，无 alpha，符合 App Store 要求）
├── tools/make_icon.py                 图标可复现生成
├── tools/swift_syntax_check.py        tree-sitter 语法树检查（无 Xcode 环境兜底）
├── build_ipa.sh                       预检 + 日志 + 产物断言 + 打包
├── .github/workflows/ios.yml          自适应工程目录、编译日志、artifact 校验
├── README.md                          构建/安装/排错/差异说明
└── DIAGNOSIS.md                       本文件
```

新增的交互：**双击顶栏收起工具栏进全屏**，全屏时点屏幕最顶部一条窄区召回（雷达屏不需要一直
挂个地址栏）。

---

## 七、验证记录（真实执行，2026-12-06）

| 检查 | 命令 | 结果 |
|---|---|---|
| Shell 语法 | `bash -n build_ipa.sh` | 通过 |
| plist 结构 | `python3` + `plistlib` 解析断言 | 通过（21 个键，显示名/横屏/ATS/无 Scene Manifest 均符合预期） |
| Swift 语法树 | `tree-sitter-swift` 解析两个 `.swift` | 两个文件 0 个 ERROR/MISSING 节点 |
| 图标 | `tools/make_icon.py` + 人眼查看 | 1024x1024 RGB，29 万字节，缩小后仍可辨识 |
| Python 脚本 | `python3 -m py_compile tools/*.py` | 通过 |
| **iOS 编译** | `xcodebuild archive` | **未执行**：本机是 Linux，没有 Xcode/XcodeGen，也无法链接 UIKit。必须在 macOS 或 GitHub Actions 上跑 `build_ipa.sh` 才能得到 IPA |
| 真机运行 | 装到 iPad | **未执行**：需要你的设备和局域网环境 |

也就是说：**代码层面能查的都查了，最终 IPA 必须在 macOS/CI 上产出**——本次交付的是可以直接
`xcodegen generate && xcodebuild` 的完整工程，而不是一个已签名/未签名的现成 IPA。

---

## 八、装到设备后建议按这个顺序验

1. 打开 App，确认是横屏、状态栏隐藏、顶栏不遮挡网页。
2. 地址栏填 `http://<PC内网IP>:8787/?token=xxx`，点“连接” → 显示「已连接」。
3. 双击顶栏 → 工具栏收起、网页全屏；点顶部窄条 → 工具栏回来。
4. 关掉 PC 上的 `run.py` → 5 秒内出现「重试 #1 … 1.5 秒后自动重试」，并逐次拉长间隔。
5. 重新启动 `run.py` → 无需操作，自动回到「已连接」。
6. 锁屏 1 分钟再解锁 → 画面仍在、不熄屏。
7. 面板里如果有 `target="_blank"` 的链接，点它应在当前页打开（不再无反应）。