import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let ocrHandler = OcrChannelHandler()
  private let pdfRenderHandler = PdfRenderChannelHandler()
  private let iosDictHandler = IosDictionaryChannelHandler()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "com.kadambari.reader.ocr") {
      let channel = FlutterMethodChannel(
        name: "com.kadambari.reader/ocr",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler(ocrHandler.handle)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "com.kadambari.reader.pdf_render") {
      let channel = FlutterMethodChannel(
        name: "com.kadambari.reader/pdf_render",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler(pdfRenderHandler.handle)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "com.kadambari.reader.ios_dict") {
      let channel = FlutterMethodChannel(
        name: "com.kadambari.reader/ios_dict",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler(iosDictHandler.handle)
    }
  }
}
