import ApplicationLibrary
import Libbox
import NetworkExtension
import Library
import Perception
import SwiftUI

struct MainView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentModel private var environments: ExtensionEnvironments
    @EnvironmentModel private var sendManager: TaildropSendManager

    @State private var selection: NavigationPage = {
        if Variant.screenshotMode,
           let pageValue = Foundation.ProcessInfo.processInfo.environment["SCREENSHOT_PAGE"],
           let page = NavigationPage(snapshotValue: pageValue)
        {
            return page
        }
        return .dashboard
    }()

    @State private var importProfile: ProfileContent?
    @State private var importRemoteProfile: ImportRemoteProfile?
    @State private var alert: AlertState?
    @State private var showGroups = false
    @State private var showConnections = false
    @State private var buttonState = ButtonVisibilityState()
    @State private var initializedTabs: Set<NavigationPage> = []
    @State private var remoteServers: [RemoteServer] = []

    private let profileEditor: (Binding<String>, Bool) -> AnyView = { text, isEditable in
        AnyView(ProfileEditorWrapperView(text: text, isEditable: isEditable))
    }

    private let ghosttyConfigEditor: (Binding<String>) -> AnyView = { text in
        AnyView(GhosttyConfigEditorWrapperView(text: text))
    }

    private var tabViewContent: some View {
        let toolsBadgeCount = environments.toolsBadgeCount + sendManager.failedSessionCount
        let accessory = remoteAccessory
        return TabView(selection: $selection) {
            ForEach(NavigationPage.tabPages, id: \.self) { page in
                NavigationStackCompat {
                    tabContent(for: page, accessoryInset: accessory)
                }
                .tag(page)
                .tabItem { page.label }
                .badge(page == .tools ? toolsBadgeCount : 0)
            }
        }
    }

    private var sidebarPages: [NavigationPage] {
        var pages: [NavigationPage] = [.dashboard]
        if buttonState.showGroupsButton {
            pages.append(.groups)
        }
        if buttonState.showConnectionsButton {
            pages.append(.connections)
        }
        pages.append(contentsOf: NavigationPage.sidebarDefaultPages)
        return pages
    }

    @available(iOS 18.0, *)
    private var adaptiveTabViewContent: some View {
        TabView(selection: $selection) {
            ForEach(sidebarPages) { page in
                Tab(value: page) {
                    TabBarPlacementReader { tabBarPlacement in
                        sidebarPageContent(for: page, remoteControlInToolbar: tabBarPlacement == .sidebar)
                    }
                } label: {
                    page.label
                }
                .badge(page == .tools ? environments.toolsBadgeCount + sendManager.failedSessionCount : 0)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChangeCompat(of: sidebarPages) { pages in
            if !pages.contains(selection) {
                selection = .dashboard
            }
        }
    }

    @available(iOS 16.0, *)
    private var splitViewContent: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
        } detail: {
            sidebarPageContent(for: selection, remoteControlInToolbar: true)
                .id(selection)
        }
    }

    @available(iOS 18.0, *)
    private struct TabBarPlacementReader<Content: View>: View {
        @Environment(\.tabBarPlacement) private var tabBarPlacement
        @ViewBuilder let content: (TabBarPlacement?) -> Content

        var body: some View {
            content(tabBarPlacement)
        }
    }

    private func sidebarPageContent(for page: NavigationPage, remoteControlInToolbar: Bool) -> some View {
        NavigationStackCompat {
            page.contentView
                .navigationTitle(page.title)
                .toolbar {
                    if remoteControlInToolbar, environments.remoteServer != nil || !remoteServers.isEmpty {
                        ToolbarItem(placement: .topBarLeading) {
                            remoteControlPicker
                        }
                        if #available(iOS 26.0, *) {
                            ToolbarSpacer(.fixed, placement: .topBarLeading)
                        }
                    }
                    if environments.remoteServer != nil {
                        ToolbarItem(placement: .topBarLeading) {
                            remoteDisconnectButton
                        }
                    }
                }
        }
        .environment(\.remoteControlInToolbar, remoteControlInToolbar)
    }

    private var remoteControlPicker: some View {
        Menu {
            RemoteControlMenuItems(servers: remoteServers)
        } label: {
            Text(environments.remoteServer?.displayName ?? String(localized: "Local Device"))
        }
    }

    private var remoteDisconnectButton: some View {
        Button {
            environments.exitRemoteControl()
        } label: {
            HStack(spacing: 8) {
                RemoteUptimeText(commandClient: environments.commandClient)
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
            }
        }
        .accessibilityLabel("Disconnect")
    }

    private func reloadRemoteServers() async {
        remoteServers = await (try? RemoteServerManager.list()) ?? []
    }

    @ViewBuilder
    private var rootContent: some View {
        if #available(iOS 18.0, *), SidebarLayout.isEnabled(horizontalSizeClass) {
            adaptiveTabViewContent
        } else if #available(iOS 16.0, *), SidebarLayout.isEnabled(horizontalSizeClass) {
            splitViewContent
        } else {
            tabViewContent
                .onAppear {
                    if !NavigationPage.tabPages.contains(selection) {
                        selection = .dashboard
                    }
                }
        }
    }

    var body: some View {
        WithPerceptionTracking {
            if Variant.screenshotMode, !Foundation.ProcessInfo.processInfo.arguments.contains("-DashboardUITest") {
                mainBody.preferredColorScheme(.dark)
            } else {
                mainBody
            }
        }
    }

    @ViewBuilder
    private func tabContent(for page: NavigationPage, accessoryInset: some View) -> some View {
        let accessory = accessoryInset
            .transaction { transaction in
                if !initializedTabs.contains(page) {
                    transaction.disablesAnimations = true
                }
            }
        let content = page.contentView
            .navigationTitle(page.title)
            .onAppear {
                if !initializedTabs.contains(page) {
                    DispatchQueue.main.async {
                        initializedTabs.insert(page)
                    }
                }
            }
        if page == .logs {
            TabAccessoryContainer(
                content: content.navigationBarTitleDisplayMode(.inline),
                accessory: accessory
            )
        } else {
            TabAccessoryContainer(
                content: content,
                accessory: accessory
            )
        }
    }

    private struct TabAccessoryContainer<Content: View, Accessory: View>: View {
        @State private var accessoryHeight: CGFloat = 0
        let content: Content
        let accessory: Accessory

        var body: some View {
            content
                .environment(\.tabBottomInset, accessoryHeight)
                .overlay(alignment: .bottom) {
                    accessory.background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: AccessoryHeightKey.self, value: proxy.size.height)
                        }
                    )
                }
                .onPreferenceChange(AccessoryHeightKey.self) { newValue in
                    accessoryHeight = newValue
                }
        }
    }

    @ViewBuilder
    private var remoteAccessory: some View {
        if environments.remoteServer != nil {
            remoteStatusBarPill
        }
    }

    private var remoteStatusBarPill: some View {
        remoteAccessoryContent
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .modifier(AccessoryPillBackgroundModifier(cornerRadius: 22))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)
    }

    private var remoteAccessoryContent: some View {
        HStack(spacing: 12) {
            RemoteStatusText(
                commandClient: environments.commandClient,
                serverName: environments.remoteServer?.displayName ?? ""
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            NavigationButtonsView(
                showGroupsButton: buttonState.showGroupsButton,
                showConnectionsButton: buttonState.showConnectionsButton,
                groupsCount: buttonState.groupsCount,
                connectionsCount: buttonState.connectionsCount,
                onGroupsTap: { showGroups = true },
                onConnectionsTap: { showConnections = true }
            )
            Divider()
            RemoteUptimeText(commandClient: environments.commandClient)
            Button {
                environments.exitRemoteControl()
            } label: {
                Label("Disconnect", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .labelStyle(.iconOnly)
            }
        }
        .padding(.horizontal)
        .tint(.primary)
        .buttonStyle(BarItemButtonStyle())
    }

    private struct RemoteStatusText: View {
        let commandClient: Library.CommandClient
        let serverName: String

        var body: some View {
            WithPerceptionTracking {
                statusText
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }

        private var statusText: Text {
            if commandClient.isConnected {
                return Text(serverName)
            } else {
                return Text("Connecting...")
            }
        }
    }

    private struct AccessoryPillBackgroundModifier: ViewModifier {
        let cornerRadius: CGFloat
        func body(content: Content) -> some View {
            if #available(iOS 26.0, *), !Variant.debugNoIOS26 {
                content.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                content.background(.bar, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
    }

    private struct BarItemButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    private var mainBody: some View {
        rootContent
            .onAppear {
                Task { await reloadRemoteServers() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .remoteServersUpdated)) { _ in
                Task { await reloadRemoteServers() }
            }
            .task { [environments] in
                for await newState in Perceptions({ Self.currentButtonState(environments) }) where newState != buttonState {
                    buttonState = newState
                }
            }
            .sheet(isPresented: $showGroups) {
                GroupsSheetContent()
            }
            .sheet(isPresented: $showConnections) {
                ConnectionsSheetContent()
            }
            .onChangeCompat(of: buttonState.showGroupsButton) { newValue in
                if !newValue {
                    showGroups = false
                }
            }
            .onChangeCompat(of: buttonState.showConnectionsButton) { newValue in
                if !newValue {
                    showConnections = false
                }
            }
            .onAppear {
                environments.postReload()
            }
            .alert($alert)
            .globalChecks()
            .onChangeCompat(of: scenePhase) { newValue in
                if newValue == .active {
                    environments.postReload()
                }
            }
            .onChangeCompat(of: selection) { newValue in
                if newValue == .logs {
                    environments.connect()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .reportReceived)) { _ in
                Task {
                    await environments.crashReportManager.refresh()
                    await environments.oomReportManager.refresh()
                    selection = .tools
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToSettingsPage)) { notification in
                guard notification.object is SettingsPage else { return }
                selection = .settings
            }
            .environment(\.selection, $selection)
            .environment(\.importProfile, $importProfile)
            .environment(\.importRemoteProfile, $importRemoteProfile)
            .environment(\.profileEditor, profileEditor)
            .environment(\.ghosttyConfigEditor, ghosttyConfigEditor)
            .handlesExternalEvents(preferring: [], allowing: ["*"])
            .onOpenURL(perform: openURL)
    }

    private static func currentButtonState(_ environments: ExtensionEnvironments) -> ButtonVisibilityState {
        var state = ButtonVisibilityState()
        if environments.remoteServer != nil {
            state.update(remoteClient: environments.commandClient)
        } else {
            state.update(
                profile: environments.extensionProfile,
                commandClient: environments.commandClient
            )
        }
        return state
    }

    private struct AccessoryHeightKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    private func openURL(url: URL) {
        if url.schemeAction == "taildrop" {
            environments.pendingTaildropEndpointTag = url.schemeQueryValue("endpoint") ?? ""
            selection = .tools
        } else if url.host == "import-remote-profile" {
            do {
                importRemoteProfile = try parseRemoteProfileImportLink(url.absoluteString)
            } catch {
                alert = AlertState(action: "parse remote profile import link", error: error)
            }
        } else if url.pathExtension == "bpf" {
            do {
                importProfile = try url.withSecurityScopedAccess {
                    try .from(Data(contentsOf: url))
                }
            } catch {
                alert = AlertState(action: "import profile from URL", error: error)
            }
        } else {
            alert = AlertState(errorMessage: String(localized: "Handled unknown URL \(url.absoluteString)"))
        }
    }
}
