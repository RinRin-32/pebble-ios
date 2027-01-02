import SwiftUI
import WebKit

struct WebView: UIViewRepresentable {
    /// SwiftUI keeps what it shows until it draws again, and behind the lock it may not. A page
    /// that was replaced would live on there, with its microphone.
    weak var view: WKWebView?

    func makeUIView(context: Context) -> UIView {
        let frame = UIView()
        guard let view else { return frame }
        view.frame = frame.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        frame.addSubview(view)
        return frame
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// The sheet of iOS for saving or sending a file.
struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
