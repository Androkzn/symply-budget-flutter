import Flutter
import UIKit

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
    let channel = FlutterMethodChannel(
      name: "symply_budget/device_identity",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    let deviceModel = UIDevice.current.model
    channel.setMethodCallHandler { call, result in
      DeviceIdentity.handle(call, deviceModel: deviceModel, result: result)
    }
  }
}
