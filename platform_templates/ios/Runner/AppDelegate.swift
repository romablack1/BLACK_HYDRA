import UIKit
import Flutter
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, UIDocumentPickerDelegate {
  private let hostChannelName = "black_hydra/host"
  private var pendingUploadPickerResult: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: hostChannelName,
        binaryMessenger: controller.binaryMessenger
      )
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else {
          result(FlutterError(code: "APP_GONE", message: "App delegate is unavailable", details: nil))
          return
        }
        switch call.method {
        case "checkJailbreak":
          result(self.checkJailbreak())
        case "pickUploadFile":
          self.presentUploadPicker(result: result)
        case "clearPickedFileTemp":
          do {
            let directory = try self.uploadStagingDirectory()
            if FileManager.default.fileExists(atPath: directory.path) {
              try FileManager.default.removeItem(at: directory)
            }
            result(true)
          } catch {
            result(FlutterError(code: "CLEAR_UPLOAD_TEMP_FAILED", message: error.localizedDescription, details: nil))
          }
        case "downloadsDirectory":
          do {
            let directory = try self.downloadsDirectory()
            result(directory.path)
          } catch {
            result(FlutterError(code: "DOWNLOADS_DIR_FAILED", message: error.localizedDescription, details: nil))
          }
        case "setKeepScreenOn":
          let arguments = call.arguments as? [String: Any]
          let enabled = arguments?["enabled"] as? Bool ?? false
          DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = enabled
            result(nil)
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }


  private func uploadStagingDirectory() throws -> URL {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let directory = base.appendingPathComponent("BlackHydra_Uploads", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func downloadsDirectory() throws -> URL {
    let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    let directory = base.appendingPathComponent("BlackHydra_Drop", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func presentUploadPicker(result: @escaping FlutterResult) {
    guard pendingUploadPickerResult == nil else {
      result(FlutterError(code: "FILE_PICKER_PENDING", message: "A file selection dialog is already open.", details: nil))
      return
    }
    guard let controller = window?.rootViewController else {
      result(FlutterError(code: "NO_ROOT_VIEW_CONTROLLER", message: "Cannot present the document picker.", details: nil))
      return
    }
    pendingUploadPickerResult = result
    let picker: UIDocumentPickerViewController
    if #available(iOS 14.0, *) {
      picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
    } else {
      picker = UIDocumentPickerViewController(documentTypes: ["public.item"], in: .import)
    }
    picker.delegate = self
    picker.allowsMultipleSelection = false
    controller.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pendingUploadPickerResult else { return }
    pendingUploadPickerResult = nil
    guard let source = urls.first else { result(nil); return }
    let accessed = source.startAccessingSecurityScopedResource()
    defer { if accessed { source.stopAccessingSecurityScopedResource() } }
    do {
      let directory = try uploadStagingDirectory()
      let rawName = source.lastPathComponent
      let safeName = rawName.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
      let staged = directory.appendingPathComponent("\(UUID().uuidString)_\(safeName)")
      // UIDocumentPicker's asCopy option supplies a local copy. FileManager
      // copies on disk; it does not materialize the full document in RAM.
      try FileManager.default.copyItem(at: source, to: staged)
      let attributes = try FileManager.default.attributesOfItem(atPath: staged.path)
      let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
      result(["name": safeName, "path": staged.path, "size": size])
    } catch {
      result(FlutterError(code: "FILE_READ_FAILED", message: error.localizedDescription, details: nil))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = pendingUploadPickerResult
    pendingUploadPickerResult = nil
    result?(nil)
  }

  func applicationWillTerminate(_ application: UIApplication) {
    UIApplication.shared.isIdleTimerDisabled = false
  }

  /// Best-effort compatibility detection. This is not a security boundary and
  /// can be bypassed by device modifications. It never escalates privileges.
  private func checkJailbreak() -> [String: Any] {
    let fileManager = FileManager.default
    let markers = [
      "/var/jb",
      "/Applications/Sileo.app",
      "/var/jb/Applications/Sileo.app",
      "/Applications/Zebra.app",
      "/var/jb/Applications/Zebra.app",
      "/usr/sbin/sshd",
      "/var/jb/usr/sbin/sshd",
      "/var/lib/dpkg",
      "/Library/MobileSubstrate"
    ]
    var signals: [String] = []
    for path in markers where fileManager.fileExists(atPath: path) {
      signals.append(path)
    }

    let probePath = "/private/var/tmp/black_hydra_probe_\(UUID().uuidString)"
    let probeURL = URL(fileURLWithPath: probePath)
    do {
      try Data("BLACK HYDRA iOS host probe".utf8).write(to: probeURL, options: .atomic)
      signals.append("outsideSandboxWrite")
      try? fileManager.removeItem(at: probeURL)
    } catch {
      // A stock iOS app is expected to be unable to write outside its sandbox.
    }

    let strongMarkerFound = !signals.isEmpty

    return [
      "jailbroken": strongMarkerFound,
      "signals": signals,
      "checkedAt": ISO8601DateFormatter().string(from: Date())
    ]
  }
}
