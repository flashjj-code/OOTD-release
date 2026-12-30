import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 导出到系统「文件」App：把已经生成好的备份包交给用户选位置保存。
///
/// 走 `forExporting:asCopy:`，不申请任何存储权限，也不把整包读进内存。
/// 保存成功与用户取消都会调用一次 `completion`，调用方据此删除临时包。
struct DocumentExporter: UIViewControllerRepresentable {
    let url: URL
    let completion: ((Bool) -> Void)?

    init(url: URL, completion: ((Bool) -> Void)? = nil) {
        self.url = url
        self.completion = completion
    }

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: ((Bool) -> Void)?
        private var finished = false

        init(_ completion: ((Bool) -> Void)?) { self.completion = completion }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(!urls.isEmpty)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(false)
        }

        private func finish(_ saved: Bool) {
            guard !finished else { return }
            finished = true
            completion?(saved)
        }
    }
}

/// 从系统「文件」App 选择备份包。
///
/// 用 `asCopy: true` 让系统先把选中的包复制到 App 沙盒，选完立刻可读，
/// 选中与「确认导入」之间用户停留多久都不会失效；用户取消时回调 nil。
struct ZipImporter: UIViewControllerRepresentable {
    let completion: (URL?) -> Void

    init(completion: @escaping (URL?) -> Void) {
        self.completion = completion
    }

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.zip], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: (URL?) -> Void
        private var finished = false

        init(_ completion: @escaping (URL?) -> Void) { self.completion = completion }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(nil)
        }

        private func finish(_ url: URL?) {
            guard !finished else { return }
            finished = true
            completion(url)
        }
    }
}
