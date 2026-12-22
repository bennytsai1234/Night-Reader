import Flutter
import LocalAuthentication
import Network
import UIKit
import WebKit

// WKWebView 的瀏覽器標識只能從網頁裡讀；讀完前要留住這個 WebView。
private enum UserAgentReader {
  private static var webView: WKWebView?

  static func read(_ completion: @escaping (String?) -> Void) {
    let webView = WKWebView(frame: .zero)
    self.webView = webView
    webView.evaluateJavaScript("navigator.userAgent") { value, _ in
      completion(value as? String)
      self.webView = nil
    }
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NightReaderChannels")
    else { return }
    let messenger = registrar.messenger()
    FlutterMethodChannel(name: "com.inkpage.reader/word_segmenter", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "wordAt" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let args = call.arguments as? [String: Any]
        guard let text = args?["text"] as? String, let offset = args?["offset"] as? Int else {
          result(nil)
          return
        }
        result(wordAt(text, offset))
      }
    // 背景瀏覽器通過 Cloudflare 檢查後，夜讀要帶著同樣的 Cookie 與瀏覽器標識
    // 去抓網頁。通行 Cookie 設成網頁程式讀不到（HttpOnly），只能從 WebKit 的
    // Cookie 存放處讀。
    FlutterMethodChannel(name: "night_reader/webview", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        case "getCookies":
          guard let url = call.arguments as? String, let host = URL(string: url)?.host else {
            result(FlutterError(code: "bad_args", message: "url is required", details: nil))
            return
          }
          WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let matched = cookies.filter { cookie in
              let domain = cookie.domain.hasPrefix(".")
                ? String(cookie.domain.dropFirst()) : cookie.domain
              return host == domain || host.hasSuffix("." + domain)
            }
            result(matched.isEmpty ? nil : matched.map { "\($0.name)=\($0.value)" }
              .joined(separator: "; "))
          }
        // 單獨登出一個書源：刪掉這些網址所在網站的 Cookie（不論路徑）。
        case "clearCookies":
          let hosts = ((call.arguments as? [String]) ?? []).compactMap { URL(string: $0)?.host }
          guard !hosts.isEmpty else {
            result(FlutterError(code: "bad_args", message: "urls are required", details: nil))
            return
          }
          let store = WKWebsiteDataStore.default().httpCookieStore
          store.getAllCookies { cookies in
            let matched = cookies.filter { cookie in
              let domain = cookie.domain.hasPrefix(".")
                ? String(cookie.domain.dropFirst()) : cookie.domain
              return hosts.contains { host in host == domain || host.hasSuffix("." + domain) }
            }
            let group = DispatchGroup()
            for cookie in matched {
              group.enter()
              store.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main) { result(nil) }
          }
        case "defaultUserAgent":
          UserAgentReader.read { result($0) }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    FlutterEventChannel(name: "night_reader/battery", binaryMessenger: messenger)
      .setStreamHandler(BatteryStreamHandler())
    // reader_device 只實作螢幕常亮。挖孔高度不實作：iOS 隱藏狀態列時安全區域不變，
    // Flutter 的上緣內距已經是穩定值。視窗亮度不實作：iOS 只能改整台裝置的亮度，
    // 離開 App 也不會恢復，閱讀器因此在 iOS 不顯示亮度條。
    FlutterMethodChannel(name: "night_reader/reader_device", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "setKeepScreenOn" else {
          result(FlutterMethodNotImplemented)
          return
        }
        UIApplication.shared.isIdleTimerDisabled = call.arguments as? Bool ?? false
        result(nil)
      }
    // 狀態列高度（system_bars 的 statusBarExtent）不實作，理由同上。App 內更新只在 Android。
    FlutterMethodChannel(name: "night_reader/system_bars", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "screenCornerRadius" else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(screenCornerRadius())
      }
    DeviceNetworkMonitor.shared.install(messenger: messenger)
    AppWindow.shared.install(messenger: messenger)
  }
}

// 手機有沒有網路（Dart 的 DeviceNetwork）：只在有人聽時才開啟系統的監看，不連任何
// 網站。系統第一次回報之前是不知道，變了才通知。
private final class DeviceNetworkMonitor {
  static let shared = DeviceNetworkMonitor()

  private var channel: FlutterMethodChannel?
  private var monitor: NWPathMonitor?
  private var online: Bool?

  func install(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "night_reader/device_network", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "watch":
        self?.watch()
        result(self?.online)
      case "unwatch":
        self?.monitor?.cancel()
        self?.monitor = nil
        self?.online = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func watch() {
    guard monitor == nil else { return }
    let next = NWPathMonitor()
    monitor = next
    next.pathUpdateHandler = { [weak self, weak next] path in
      guard let self, let next, self.monitor === next else { return }
      let online = Self.online(path)
      if online == self.online { return }
      self.online = online
      self.channel?.invokeMethod("changed", arguments: online)
    }
    next.start(queue: .main)
  }

  // 使用者關掉夜讀的行動數據或 Wi-Fi 權限時，手機是有網路的：回 nil（不知道），
  // 不說成手機沒有網路。
  private static func online(_ path: NWPath) -> Bool? {
    switch path.status {
    case .satisfied: return true
    case .unsatisfied: return path.unsatisfiedReason == .notAvailable ? false : nil
    default: return nil
    }
  }
}

// 系統開場之後的第一個視窗與離開時的遮罩都用書架底色。只快取模式和兩個色值，
// 不進夜讀的設定、同步或裝置備份。快取被系統清掉時沿用新安裝的純黑底。
private struct LaunchTheme: Codable, Equatable {
  enum Mode: String, Codable { case light, dark, system }

  let mode: Mode
  let lightColor: UInt32
  let darkColor: UInt32

  init?(_ args: [String: Any]) {
    guard let name = args["mode"] as? String, let mode = Mode(rawValue: name),
      let light = args["lightColor"] as? UInt32, let dark = args["darkColor"] as? UInt32
    else { return nil }
    self.mode = mode
    lightColor = light
    darkColor = dark
  }

  private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("night-reader-launch.json")

  static func load() -> LaunchTheme? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(LaunchTheme.self, from: data)
  }

  func save() throws {
    try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
  }

  var background: UIColor {
    func opaque(_ value: UInt32) -> UIColor {
      UIColor(
        red: CGFloat((value >> 16) & 255) / 255,
        green: CGFloat((value >> 8) & 255) / 255,
        blue: CGFloat(value & 255) / 255,
        alpha: 1)
    }
    switch mode {
    case .light: return opaque(lightColor)
    case .dark: return opaque(darkColor)
    case .system:
      let light = opaque(lightColor)
      let dark = opaque(darkColor)
      return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
  }
}

// 全螢幕選擇器關閉時，Flutter 的根視圖才會連同遮罩一起回到視窗。
private final class WindowCover: UIView {
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil, !(superview is UIWindow) {
      AppWindow.shared.offerRetry()
    }
  }
}

final class AppWindow {
  static let shared = AppWindow()

  private weak var window: UIWindow?
  private var savedTheme: LaunchTheme?
  private var background: UIColor
  private var lockChannel: FlutterMethodChannel?
  // Flutter 送來這台手機的隱私設定前，若先切出去也要蓋住。
  private var coverEnabled = true
  private var cover: UIView?
  private var generation = 0

  private init() {
    let theme = LaunchTheme.load()
    savedTheme = theme
    background = theme?.background ?? .black
  }

  func attach(_ window: UIWindow) {
    self.window = window
    applyBackground()
    if cover != nil { coverOnLeave() }
  }

  private func applyBackground() {
    window?.backgroundColor = background
    let controller = window?.rootViewController as? FlutterViewController
    controller?.splashScreenView?.backgroundColor = background
    controller?.viewIfLoaded?.backgroundColor = background
    cover?.backgroundColor = background
  }

  private func setTheme(_ arguments: Any?) -> Bool {
    guard let args = arguments as? [String: Any], let theme = LaunchTheme(args) else { return false }
    if args["nextLaunchOnly"] as? Bool != true {
      background = theme.background
      applyBackground()
    }
    if theme == savedTheme { return true }
    do {
      try theme.save()
      savedTheme = theme
      return true
    } catch {
      return false
    }
  }

  func install(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "night_reader/launch_screen", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard call.method == "setTheme" else { return result(FlutterMethodNotImplemented) }
        result(self?.setTheme(call.arguments) ?? false)
      }
    let channel = FlutterMethodChannel(name: "night_reader/app_lock", binaryMessenger: messenger)
    lockChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "configure":
        let args = call.arguments as? [String: Any]
        self.coverEnabled = args?["cover"] as? Bool == true
        if self.window?.windowScene?.activationState == .background { self.coverOnLeave() }
        result(nil)
      case "coverId":
        result(self.flutterCoverId)
      case "uncover":
        if let id = call.arguments as? Int, id == self.flutterCoverId {
          self.cover?.removeFromSuperview()
          self.cover = nil
        }
        result(nil)
      case "supported":
        result(true)
      case "faceIdStatus":
        result(Self.faceIdStatus())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // 鎖的畫面也要蓋住。每次失焦都換序號，上一趟延遲送來的回覆不能掀開這次的遮罩。
  func coverOnLeave() {
    guard coverEnabled || cover != nil, let window else { return }
    generation += 1
    let view = cover ?? WindowCover()
    view.frame = window.bounds
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.backgroundColor = background
    view.accessibilityViewIsModal = true
    view.subviews.forEach { $0.removeFromSuperview() }
    window.addSubview(view)
    cover = view
  }

  private var activeCoverId: Int? {
    guard let window, window.windowScene?.activationState == .foregroundActive,
      cover?.window === window
    else { return nil }
    return generation
  }

  private var flutterCoverId: Int? {
    guard let window, window.rootViewController?.viewIfLoaded?.window === window else { return nil }
    return activeCoverId
  }

  // 系統全螢幕選檔或選圖時，Flutter 視圖會離開視窗，關閉選擇器才會收到 resumed。
  // 確認原生頁確實在同一個視窗，才把實底移到 Flutter 上，讓讀者能操作選擇器。
  private func keepPickerAccessible() -> Bool {
    guard let window, window.windowScene?.activationState == .foregroundActive,
      let cover, cover.superview === window,
      let root = window.rootViewController as? FlutterViewController,
      let flutter = root.viewIfLoaded, flutter.window == nil,
      var presented = root.presentedViewController
    else { return false }
    while let next = presented.presentedViewController { presented = next }
    guard !(presented is FlutterViewController), !presented.isBeingPresented,
      !presented.isBeingDismissed, let front = presented.viewIfLoaded, front.window === window,
      !front.isHidden, front.alpha == 1, !front.bounds.isEmpty
    else { return false }
    cover.subviews.forEach { $0.removeFromSuperview() }
    cover.frame = flutter.bounds
    flutter.addSubview(cover)
    return true
  }

  func didBecomeActive() {
    guard cover != nil, !keepPickerAccessible() else { return }
    offerRetry()
  }

  // 超時只給重試。若回到前景時原生頁還在轉場，顯示和點擊按鈕前再確認一次。
  fileprivate func offerRetry() {
    let id = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      guard let self, id == self.activeCoverId, !self.keepPickerAccessible(),
        let view = self.cover, view.subviews.isEmpty
      else { return }
      let button = UIButton(configuration: .filled())
      button.setTitle("重試", for: .normal)
      button.addAction(UIAction { [weak self] _ in
        guard let self, id == self.activeCoverId, !self.keepPickerAccessible() else { return }
        self.lockChannel?.invokeMethod("retryUncover", arguments: nil)
      }, for: .touchUpInside)
      button.sizeToFit()
      button.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      button.autoresizingMask = [
        .flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin,
      ]
      view.addSubview(button)
    }
  }

  // 「權限」頁的 Face ID：none（這台不是 Face ID）、available、denied（使用者
  // 不讓夜讀用）、notEnrolled（還沒設定 Face ID）。
  private static func faceIdStatus() -> String {
    let context = LAContext()
    var error: NSError?
    let usable = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    guard context.biometryType == .faceID else { return "none" }
    if usable { return "available" }
    switch LAError.Code(rawValue: error?.code ?? 0) {
    case .some(.biometryNotAvailable): return "denied"
    case .some(.biometryNotEnrolled): return "notEnrolled"
    // 失敗太多次被系統暫時鎖住：不是使用者不允許，不帶去系統設定。
    case .some(.biometryLockout): return "available"
    default: return "denied"
    }
  }
}

// 換頁轉場中新頁帶的螢幕圓角。系統沒有公開 API：Telegram 正式版依機型查表，
// 它的測試程式讀 UIScreen 的 _displayCornerRadius，這裡也這樣讀；讀不到時回
// nil，就不加圓角。
private func screenCornerRadius() -> Double? {
  let key = "_displayCornerRadius"
  guard UIScreen.main.responds(to: NSSelectorFromString(key)),
    let radius = UIScreen.main.value(forKey: key) as? CGFloat, radius > 0
  else { return nil }
  return Double(radius)
}

// Flutter 引擎的 ICU 不含中文詞典，長按選詞靠系統斷詞。offset 與回傳值都是
// UTF-16 位置，與 Dart 字串一致；標點與空白不算詞，回傳 nil 讓 Dart 端只選單一字元。
private func wordAt(_ text: String, _ offset: Int) -> [Int]? {
  let string = text as NSString
  guard offset >= 0, offset < string.length else { return nil }
  guard
    let tokenizer = CFStringTokenizerCreate(
      nil, string as CFString, CFRange(location: 0, length: string.length),
      kCFStringTokenizerUnitWord, Locale(identifier: "zh-Hant") as CFLocale)
  else { return nil }
  let type = CFStringTokenizerGoToTokenAtIndex(tokenizer, offset)
  if type.isEmpty { return nil }
  let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
  guard range.location != kCFNotFound, range.length > 0 else { return nil }
  return [range.location, range.location + range.length]
}

// 電量與充電狀態；只在 Dart 端有訂閱時才開啟電池監控。
private class BatteryStreamHandler: NSObject, FlutterStreamHandler {
  private var sink: FlutterEventSink?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    sink = events
    let device = UIDevice.current
    device.isBatteryMonitoringEnabled = true
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(batteryChanged),
      name: UIDevice.batteryLevelDidChangeNotification, object: nil)
    center.addObserver(
      self, selector: #selector(batteryChanged),
      name: UIDevice.batteryStateDidChangeNotification, object: nil)
    batteryChanged()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    NotificationCenter.default.removeObserver(self)
    UIDevice.current.isBatteryMonitoringEnabled = false
    sink = nil
    return nil
  }

  @objc private func batteryChanged() {
    let device = UIDevice.current
    // 模擬器與取不到電量時 batteryLevel 為 -1。
    guard device.batteryLevel >= 0 else { return }
    sink?([
      "percent": Int((device.batteryLevel * 100).rounded()),
      "charging": device.batteryState == .charging || device.batteryState == .full,
    ])
  }
}
