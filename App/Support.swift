import MessageUI
import SwiftUI

/// Bug reports, suggestions and passing the app on.
enum Support {
    static let address = "contact@rahnstavar.com"
    static let subject = "GPX to Reel feedback"
    /// Where the app can be had. Change this to the App Store page once there is one.
    static let link = URL(string: "https://github.com/rahns/gpx-editor")!

    static let privacy = URL(string: "https://github.com/rahns/gpx-editor/blob/main/PRIVACY.md")!

    static var version: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// Room to write, then what's needed to look into a problem. Nothing about where someone has been.
    @MainActor static func body(_ studio: StudioModel) -> String {
        var lines = ["", "", "", "GPX to Reel \(version), iOS \(UIDevice.current.systemVersion), \(model)"]
        if let board = studio.board {
            let s = board.settings, r = board.route
            lines.append("\(r.points.count) points, \(r.legs.count) stretches, \(Int(board.duration)) s, \(s.aspect.rawValue) \(s.resolution)p \(s.fps) fps, \(s.mapStyle.rawValue)\(s.terrain ? ", 3D landscape" : "")\(s.globe ? "" : ", flat")")
        }
        return lines.joined(separator: "\n")
    }

    /// For example "iPhone16,1".
    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The same email for another email app.
    @MainActor static func email(_ studio: StudioModel) -> URL? {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = address
        c.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body(studio))]
        return c.url
    }
}

struct ShareAppButton: View {
    var body: some View {
        ShareLink(item: Support.link, subject: Text("GPX to Reel"), message: Text("I'm turning my trips into videos with GPX to Reel. Get it here:")) {
            Label("Share GPX to Reel", systemImage: "square.and.arrow.up")
        }
    }
}

/// Opens an email with the app's version filled in; without Mail set up, the phone's other email app.
struct FeedbackButton: View {
    let studio: StudioModel
    @State private var writing = false
    @State private var noMail = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Report a Bug or Suggest Something", systemImage: "envelope") {
            if MFMailComposeViewController.canSendMail() {
                writing = true
            } else if let url = Support.email(studio) {
                openURL(url) { opened in
                    if !opened {
                        UIPasteboard.general.string = Support.address
                        noMail = true
                    }
                }
            }
        }
        .sheet(isPresented: $writing) { FeedbackMail(message: Support.body(studio)).ignoresSafeArea() }
        .alert("No Email App Found", isPresented: $noMail) {
            Button("OK") {}
        } message: { Text("Write to \(Support.address). The address has been copied.") }
    }
}

struct FeedbackMail: UIViewControllerRepresentable {
    let message: String
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([Support.address])
        mail.setSubject(Support.subject)
        mail.setMessageBody(message, isHTML: false)
        return mail
    }

    func updateUIViewController(_ mail: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        private let done: () -> Void

        init(_ done: @escaping () -> Void) { self.done = done }

        func mailComposeController(_ mail: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) { done() }
    }
}
