import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// 阅读时收起红绿灯，鼠标移到窗口上下边缘唤出菜单时再淡入。
  private func setTrafficLights(_ visible: Bool) {
    let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) }
    if visible { buttons.forEach { $0.isHidden = false } }
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = 0.18
      buttons.forEach { $0.animator().alphaValue = visible ? 1 : 0 }
    }, completionHandler: {
      // 动画途中又被要求显示时不再隐藏
      if !visible { buttons.filter { $0.alphaValue == 0 }.forEach { $0.isHidden = true } }
    })
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.isMovableByWindowBackground = true
    self.styleMask.insert(.fullSizeContentView)
    self.setFrame(windowFrame, display: true)
    self.contentMinSize = NSSize(width: 480, height: 600)
    self.setFrameAutosaveName("Main") // 记住窗口大小和位置

    let channel = FlutterMethodChannel(name: "ark/reader_window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "trafficLights", let args = call.arguments as? [String: Bool], let visible = args["visible"], let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.setTrafficLights(visible)
      result(nil)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
