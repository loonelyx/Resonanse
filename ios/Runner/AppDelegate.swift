import Flutter
import Security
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
    guard let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "ResonanseSecureStorage"
    ) else { return }
    let channel = FlutterMethodChannel(
      name: "com.resonanse.app/secure_storage",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard let arguments = call.arguments as? [String: Any],
            let key = arguments["key"] as? String,
            !key.isEmpty else {
        result(FlutterError(code: "invalid_key", message: "Key is required", details: nil))
        return
      }
      let service = "com.resonanse.resonanse.secure-storage"
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: key,
      ]

      switch call.method {
      case "read":
        var readQuery = query
        readQuery[kSecReturnData as String] = true
        readQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(readQuery as CFDictionary, &item)
        if status == errSecItemNotFound {
          result(nil)
        } else if status == errSecSuccess,
                  let data = item as? Data,
                  let value = String(data: data, encoding: .utf8) {
          result(value)
        } else {
          result(FlutterError(code: "keychain_read", message: "Keychain read failed", details: status))
        }
      case "write":
        guard let value = arguments["value"] as? String,
              let data = value.data(using: .utf8) else {
          result(FlutterError(code: "invalid_value", message: "Value is required", details: nil))
          return
        }
        SecItemDelete(query as CFDictionary)
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(insert as CFDictionary, nil)
        status == errSecSuccess
          ? result(true)
          : result(FlutterError(code: "keychain_write", message: "Keychain write failed", details: status))
      case "delete":
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
          result(true)
        } else {
          result(FlutterError(code: "keychain_delete", message: "Keychain delete failed", details: status))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let externalLinksChannel = FlutterMethodChannel(
      name: "com.resonanse.app/external_links",
      binaryMessenger: registrar.messenger()
    )
    externalLinksChannel.setMethodCallHandler { call, result in
      guard call.method == "openHttpsUrl" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let arguments = call.arguments as? [String: Any],
            let rawUrl = arguments["url"] as? String,
            let url = URL(string: rawUrl),
            url.scheme?.lowercased() == "https" else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in
        result(opened)
      }
    }
  }
}
