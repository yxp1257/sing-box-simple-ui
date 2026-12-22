import ApplicationLibrary
import Foundation
import Library
import Perception
import SwiftUI

@main
struct Application: App {
    @UIApplicationDelegateAdaptor private var appDelegate: ApplicationDelegate
    @StateModel private var environments = ExtensionEnvironments()
    @StateModel private var peerStore = TailscaleSSHPeerStore()
    @StateModel private var tailscaleViewModel = TailscaleStatusViewModel()
    @StateModel private var taildropSendManager = TaildropSendManager()
    @StateModel private var taildropInbox = TaildropInboxViewModel()

    init() {
        guard LaunchCheck.problem == nil else { return }
        Task { @MainActor in
            await ImportedFontStore.shared.bootstrap()
        }
    }

    var body: some Scene {
        WindowGroup {
            if let problem = LaunchCheck.problem {
                LaunchProblemView(problem: problem)
            } else {
                MainView()
                    .tailscaleStatusSubscription(tailscaleViewModel, environments: environments, peerStore: peerStore)
                    .environmentModel(environments)
                    .environmentModel(peerStore)
                    .environmentModel(tailscaleViewModel)
                    .environmentModel(taildropSendManager)
                    .environmentModel(taildropInbox)
            }
        }
    }
}

// Both launch paths use this result before reading fonts, crash reports or settings.
// A private database would hide existing profiles and be invisible to the VPN extension.
enum LaunchCheck {
    struct Problem {
        let title: String
        let detail: String
        let group: String?
    }

    static let problem: Problem? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let base = info["BasePackageIdentifier"] as? String, !base.isEmpty,
              let group = info["AppGroupIdentifier"] as? String, !group.isEmpty
        else {
            return Problem(
                title: "应用标识不完整",
                detail: "请用原始 IPA 重新签名，保留 Info.plist 中的 BasePackageIdentifier 和 AppGroupIdentifier。",
                group: nil
            )
        }
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else {
            return Problem(
                title: "无法访问共享目录",
                detail: "请检查主程序和 VPN 扩展的签名，确认两者都获准使用下方的 App Group。此时无需卸载或清除配置。",
                group: group
            )
        }
        return nil
    }()
}

private struct LaunchProblemView: View {
    let problem: LaunchCheck.Problem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(verbatim: "sing-box").font(.largeTitle.bold())
                Divider()
                Label {
                    Text(verbatim: problem.title).font(.title2.bold())
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                Text(verbatim: problem.detail)
                if let group = problem.group {
                    identifier("App Group", group)
                }
                if let bundleID = Bundle.main.bundleIdentifier {
                    identifier("Bundle ID", bundleID)
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func identifier(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: name).font(.subheadline).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
    }
}
