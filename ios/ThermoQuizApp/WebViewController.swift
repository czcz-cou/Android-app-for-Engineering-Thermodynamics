import UIKit
import WebKit
import PhotosUI

// MARK: - Local Note Image URL Scheme Handler (thermo-note://img/<filename>)
final class NoteImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let noteImagesDir: URL

    init(noteImagesDir: URL) {
        self.noteImagesDir = noteImagesDir
        super.init()
    }

    static func isSafeFilename(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("..") else { return false }
        let lower = name.lowercased()
        return lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
            || lower.hasSuffix(".png") || lower.hasSuffix(".webp")
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "ThermoNote", code: 400))
            return
        }
        let rawName = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        guard Self.isSafeFilename(rawName) else {
            urlSchemeTask.didFailWithError(NSError(domain: "ThermoNote", code: 403))
            return
        }
        let fileURL = noteImagesDir.appendingPathComponent(rawName)
        guard let data = try? Data(contentsOf: fileURL) else {
            urlSchemeTask.didFailWithError(NSError(domain: "ThermoNote", code: 404))
            return
        }
        let mime: String
        let lower = rawName.lowercased()
        if lower.hasSuffix(".png") {
            mime = "image/png"
        } else if lower.hasSuffix(".webp") {
            mime = "image/webp"
        } else {
            mime = "image/jpeg"
        }
        let resp = URLResponse(
            url: url,
            mimeType: mime,
            expectedContentLength: data.count,
            textEncodingName: nil
        )
        urlSchemeTask.didReceive(resp)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Synchronous local disk read completes immediately.
    }
}

// MARK: - Main Full-Bleed WKWebView Controller
final class WebViewController: UIViewController {
    private var webView: WKWebView!
    private var statusBarStyle: UIStatusBarStyle = .darkContent
    private var pendingNoteQid: String?

    private let ioQueue = DispatchQueue(label: "com.thermo.quizapp.io", qos: .userInitiated)
    private let stateFileName = "thermo_study_state.json"
    private let noteImagesDirName = "note_images"

    private var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var stateFileURL: URL {
        documentsDir.appendingPathComponent(stateFileName)
    }

    private var noteImagesDirURL: URL {
        let dir = documentsDir.appendingPathComponent(noteImagesDirName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        statusBarStyle
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        setupWebView()
        loadBundledApp()
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")

        let contentController = WKUserContentController()
        contentController.add(self, name: "iosBridge")

        let bootstrapJS = buildBridgeBootstrapScript()
        let script = WKUserScript(
            source: bootstrapJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(script)
        config.userContentController = contentController

        let schemeHandler = NoteImageSchemeHandler(noteImagesDir: noteImagesDirURL)
        config.setURLSchemeHandler(schemeHandler, forURLScheme: "thermo-note")

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.isOpaque = true
        wv.backgroundColor = .white
        wv.scrollView.backgroundColor = .white
        wv.scrollView.bounces = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsLinkPreview = false
        wv.uiDelegate = self
        wv.navigationDelegate = self

        view.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: view.topAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        self.webView = wv
    }

    private func loadBundledApp() {
        guard let wwwURL = Bundle.main.url(forResource: "www", withExtension: nil) else {
            showFallbackError("未找到内置题库资源目录（www），请重新构建安装包。")
            return
        }
        let indexURL = wwwURL.appendingPathComponent("index.html")
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            showFallbackError("未找到内置入口文件（www/index.html），请重新构建安装包。")
            return
        }
        webView.loadFileURL(indexURL, allowingReadAccessTo: wwwURL)
    }

    private func showFallbackError(_ message: String) {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = message
        label.numberOfLines = 0
        label.textColor = .label
        label.font = .systemFont(ofSize: 16, weight: .medium)
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    // MARK: - Synchronous Bridge Bootstrap (100% parity with Android AppBridge)
    private func readInitialStateString() -> String {
        guard let data = try? Data(contentsOf: stateFileURL),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    private func computeStorageStatsJSON() -> String {
        let fm = FileManager.default
        var count = 0
        var totalBytes: Int64 = 0
        if let files = try? fm.contentsOfDirectory(
            at: noteImagesDirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for f in files {
                if let vals = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   vals.isRegularFile == true {
                    count += 1
                    totalBytes += Int64(vals.fileSize ?? 0)
                }
            }
        }
        return "{\"imageCount\":\(count),\"imageBytes\":\(totalBytes)}"
    }

    private func jsQuoted(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              let arrStr = String(data: data, encoding: .utf8),
              arrStr.count >= 2 else {
            return "\"\""
        }
        return String(arrStr.dropFirst().dropLast())
    }

    private func buildBridgeBootstrapScript() -> String {
        let initialStateJS = jsQuoted(readInitialStateString())
        let initialStatsJS = jsQuoted(computeStorageStatsJSON())
        return """
        (function() {
          window.__IOS_INITIAL_STATE__ = \(initialStateJS);
          window.__IOS_STORAGE_STATS__ = \(initialStatsJS);
          window.__IOS_NATIVE__ = true;
          function post(payload) {
            try {
              window.webkit.messageHandlers.iosBridge.postMessage(payload);
            } catch (e) {}
          }
          window.AppBridge = {
            loadState: function() {
              return window.__IOS_INITIAL_STATE__ || "";
            },
            saveState: function(json) {
              if (typeof json !== "string") return false;
              window.__IOS_INITIAL_STATE__ = json;
              post({ action: "saveState", json: json });
              return true;
            },
            pickNoteImage: function(qid) {
              post({ action: "pickNoteImage", qid: String(qid || "") });
            },
            getNoteImageDataUrl: function(filename) {
              if (!filename) return "";
              return "thermo-note://img/" + encodeURIComponent(String(filename));
            },
            deleteNoteImage: function(filename) {
              if (!filename) return false;
              post({ action: "deleteNoteImage", filename: String(filename) });
              return true;
            },
            getStorageStats: function() {
              return window.__IOS_STORAGE_STATS__ || '{"imageCount":0,"imageBytes":0}';
            },
            vibrate: function(ms) {
              post({ action: "vibrate", ms: Number(ms || 15) });
            },
            setThemeBar: function(hexColor, lightIcons) {
              post({ action: "setThemeBar", hexColor: String(hexColor || "#FFFFFF"), lightIcons: !!lightIcons });
            },
            shareText: function(title, content) {
              post({ action: "shareText", title: String(title || ""), content: String(content || "") });
            }
          };
        })();
        """
    }

    private func syncStorageStatsToJS() {
        let statsJS = jsQuoted(computeStorageStatsJSON())
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__IOS_STORAGE_STATS__ = \(statsJS);", completionHandler: nil)
        }
    }

    private func parseHexColor(_ hex: String) -> UIColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }
}

// MARK: - WKScriptMessageHandler
extension WebViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "iosBridge",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        switch action {
        case "saveState":
            if let json = body["json"] as? String {
                let targetURL = stateFileURL
                ioQueue.async {
                    if let data = json.data(using: .utf8) {
                        try? data.write(to: targetURL, options: .atomic)
                    }
                }
            }

        case "pickNoteImage":
            let qid = body["qid"] as? String ?? ""
            guard !qid.isEmpty else { return }
            pendingNoteQid = qid
            var pickerConfig = PHPickerConfiguration()
            pickerConfig.filter = .images
            pickerConfig.selectionLimit = 6
            let picker = PHPickerViewController(configuration: pickerConfig)
            picker.delegate = self
            present(picker, animated: true)

        case "deleteNoteImage":
            if let filename = body["filename"] as? String,
               NoteImageSchemeHandler.isSafeFilename(filename) {
                let fileURL = noteImagesDirURL.appendingPathComponent(filename)
                ioQueue.async { [weak self] in
                    try? FileManager.default.removeItem(at: fileURL)
                    self?.syncStorageStatsToJS()
                }
            }

        case "vibrate":
            let ms = body["ms"] as? Int ?? 15
            let style: UIImpactFeedbackGenerator.FeedbackStyle = ms >= 20 ? .medium : .light
            let gen = UIImpactFeedbackGenerator(style: style)
            gen.prepare()
            gen.impactOccurred()

        case "setThemeBar":
            let hex = body["hexColor"] as? String ?? "#FFFFFF"
            let lightIcons = body["lightIcons"] as? Bool ?? true
            statusBarStyle = lightIcons ? .darkContent : .lightContent
            if let color = parseHexColor(hex) {
                view.backgroundColor = color
                webView.backgroundColor = color
                webView.scrollView.backgroundColor = color
            }
            setNeedsStatusBarAppearanceUpdate()

        case "shareText":
            let title = body["title"] as? String ?? ""
            let content = body["content"] as? String ?? ""
            guard !content.isEmpty else { return }
            let ac = UIActivityViewController(activityItems: [content], applicationActivities: nil)
            if !title.isEmpty {
                ac.setValue(title, forKey: "subject")
            }
            if let pop = ac.popoverPresentationController {
                pop.sourceView = view
                pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
                pop.permittedArrowDirections = []
            }
            present(ac, animated: true)

        default:
            break
        }
    }
}

// MARK: - PHPickerViewControllerDelegate (Multi-Select Note Photos, Zero Permission Prompt)
extension WebViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let qid = pendingNoteQid else { return }
        pendingNoteQid = nil
        guard !results.isEmpty else { return }

        let group = DispatchGroup()
        let lock = NSLock()
        var savedNames: [String] = []
        let baseTs = Int64(Date().timeIntervalSince1970 * 1000)
        let dir = noteImagesDirURL

        for (idx, item) in results.enumerated() {
            let provider = item.itemProvider
            guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
            group.enter()
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                defer { group.leave() }
                guard let image = object as? UIImage,
                      let compressed = self?.compressImage(image, maxDimension: 1280, quality: 0.82) else { return }
                let fname = "note_\(baseTs)_\(idx).jpg"
                let outURL = dir.appendingPathComponent(fname)
                if (try? compressed.write(to: outURL, options: .atomic)) != nil {
                    lock.lock()
                    savedNames.append(fname)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self, !savedNames.isEmpty else { return }
            savedNames.sort()
            self.syncStorageStatsToJS()
            guard let namesData = try? JSONSerialization.data(withJSONObject: savedNames),
                  let namesJSON = String(data: namesData, encoding: .utf8) else { return }
            let js = "window.onNativeNoteImagesAdded && window.onNativeNoteImagesAdded(\(self.jsQuoted(qid)), \(namesJSON));"
            self.webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func compressImage(_ image: UIImage, maxDimension: CGFloat, quality: CGFloat) -> Data? {
        let size = image.size
        let maxSide = max(size.width, size.height)
        let targetImage: UIImage
        if maxSide > maxDimension && maxSide > 0 {
            let scale = maxDimension / maxSide
            let newSize = CGSize(width: round(size.width * scale), height: round(size.height * scale))
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            targetImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            targetImage = image
        }
        return targetImage.jpegData(compressionQuality: quality)
    }
}

// MARK: - WKUIDelegate (Native iOS Alert / Confirm / Prompt)
extension WebViewController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = UIAlertController(title: "确认操作", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: prompt, message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = defaultText
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        present(alert, animated: true)
    }
}

// MARK: - WKNavigationDelegate (Crash Recovery)
extension WebViewController: WKNavigationDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadBundledApp()
    }
}
