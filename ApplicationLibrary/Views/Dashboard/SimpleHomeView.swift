#if os(iOS)
    import Foundation
    import UIKit
    import Libbox
    import Library
    import NetworkExtension
    import Perception
    import SwiftUI

    /// Local iOS dashboard. Remote sessions continue to use the upstream dashboard.
    @MainActor
    public struct SimpleHomeView: View {
        @Environment(\.scenePhase) private var scenePhase
        @EnvironmentModel private var environments: ExtensionEnvironments
        @StateModel private var groupViewModel = GroupListViewModel()
        // 复用原仪表盘的 ViewModel 加载配置列表（负责设置 environments.emptyProfiles）
        @StateModel private var dashboardViewModel = DashboardViewModel()
        @State private var alert: AlertState?
        @State private var isStarting = false
        @State private var isChanging = false
        @Environment(\.horizontalSizeClass) private var sizeClass
        @Environment(\.dynamicTypeSize) private var textSize
        @AppStorage("monoShowTraffic") private var showTraffic = true
        @State private var clashMode = ""
        /// 已展开的节点分组（默认全部收起，只显示当前节点一行）
        @State private var expandedGroups: Set<String> = []
        @State private var showNewProfile = false
        @State private var profileToEdit: Profile?
        @State private var profileListExpanded = false
        @State private var showGroupsSheet = false
        @State private var showConnections = false
        @State private var showModuleSettings = false
        @AppStorage("homeModuleConnections") private var showConnectionsModule = true
        @AppStorage("homeModuleProxyTun") private var showProxyTunModule = true
        @AppStorage("homeModuleMode") private var showModeModule = true
        @AppStorage("homeModuleNode") private var showNodeModule = true
        @State private var swipeOffsets: [Int64: CGFloat] = [:]
        @State private var tunEnabled = true
        @State private var renameTarget: Library.ProfilePreview?
        @State private var renameText = ""
        @StateModel private var overviewViewModel = OverviewViewModel()

        public init() {}

        public var body: some View {
            WithPerceptionTracking {
                @Bindable var environments = environments
                Group {
                    if environments.remoteServer != nil {
                        // 远程控制模式仍用原仪表盘，不改变原有行为
                        DashboardView()
                    } else {
                        homeContent
                            .alert($groupViewModel.alert)
                            .alert($dashboardViewModel.alert)
                            .alert($overviewViewModel.alert)
                    }
                }
                .alert($alert)
                .alert("编辑名称", isPresented: Binding(
                    get: { renameTarget != nil },
                    set: { if !$0 { renameTarget = nil } }
                )) {
                    TextField("名称", text: $renameText)
                    Button("取消", role: .cancel) { renameTarget = nil }
                    Button("保存") {
                        if let target = renameTarget {
                            renameProfile(target, to: renameText)
                        }
                        renameTarget = nil
                    }
                }
                .sheet(isPresented: $showNewProfile, onDismiss: {
                    environments.profileUpdate.send()
                }, content: {
                    ProfileCard.NewProfileNavigationView()
                        .environmentModel(environments)
                })
                .sheet(item: $profileToEdit, onDismiss: {
                    environments.profileUpdate.send()
                }, content: { profile in
                    // 直接进源码编辑器（远程配置只读），不再先停在名称/类型页
                    NavigationSheet(title: "编辑源码") {
                        EditProfileContentView(.init(profileID: profile.mustID, readOnly: profile.type == .remote))
                            .environmentModel(environments)
                    }
                })
                .sheet(item: $environments.pendingImportRemoteProfile) { request in
                    NavigationSheet(title: "Import Profile", onDismiss: {
                        environments.profileUpdate.send()
                    }, content: {
                        NewProfileView(.init(name: request.name, url: request.url))
                            .environmentModel(environments)
                    })
                    .environment(\.tabBottomInset, 0)
                }
                .onAppear {
                    groupViewModel.connect()
                    environments.connect()
                    clashMode = environments.commandClient.clashMode
                    dashboardViewModel.setEnvironments(environments)
                    Task {
                        await dashboardViewModel.reload()
                        await dashboardViewModel.reloadSystemProxy()
                        tunEnabled = !(await SharedPreferences.excludeDefaultRoute.get())
                    }
                }
                .onReceive(environments.selectedProfileUpdate) { _ in
                    Task { await dashboardViewModel.updateSelectedProfile() }
                }
                .onReceive(environments.profileUpdate) { _ in
                    Task {
                        await dashboardViewModel.reload()
                    }
                }
                .onChangeCompat(of: scenePhase) { phase in
                    guard phase == .active else { return }
                    environments.connect()
                }
                .onChangeCompat(of: environments.extensionProfile?.status) { status in
                    if status == .disconnected || status == nil {
                        showGroupsSheet = false
                        showConnections = false
                        expandedGroups.removeAll()
                        groupViewModel.setGroups([])
                    }
                    if isStarting {
                        if status == .disconnected {
                            isStarting = false
                        } else if status?.isConnectedStrict == true {
                            isStarting = false
                            environments.commandClient.connect()
                        }
                    }
                    if status?.isConnectedStrict == true {
                        environments.connect()
                        Task {
                            // 等核心起来再查系统代理状态，避免连接前查到不可用一直灰着
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                            await dashboardViewModel.reloadSystemProxy()
                        }
                    }
                }
                .onChangeCompat(of: environments.commandClient.clashMode) { newValue in
                    clashMode = newValue
                }
                .task {
                    for await groups in Perceptions({ environments.commandClient.groups }) {
                        groupViewModel.setGroups(groups)
                    }
                }
            }
        }

        // MARK: - 状态推导

        private var profile: ExtensionProfile? {
            environments.extensionProfile
        }

        private var status: NEVPNStatus? {
            profile?.status
        }

        private var isConnected: Bool {
            status?.isConnectedStrict == true
        }

        /// 当前出口：第一个可选择分组的已选节点；没有分组时为 nil
        private var currentGroup: Library.OutboundGroup? {
            groupViewModel.groups.first(where: { $0.selectable }) ?? groupViewModel.groups.first
        }

        // MARK: - 页面

        private var homeContent: some View {
            ScrollView {
                VStack(spacing: 10) {
                    header
                    serviceControl
                    if showTraffic || showConnectionsModule { trafficCard }
                    if showProxyTunModule { proxyTunRow }
                    if showModeModule, isConnected, environments.commandClient.isConnected,
                       !environments.commandClient.clashModeList.isEmpty {
                        modePicker
                    }
                    if showNodeModule, isConnected, let group = currentGroup {
                        nodeSummary(group)
                    }
                    if environments.extensionProfileLoading || dashboardViewModel.isLoading {
                        ProgressView().frame(minHeight: 72)
                    } else if profile == nil {
                        InstallProfileButton { await environments.reload() }
                            .padding().monoCard()
                        if environments.emptyProfiles { importButton }
                    } else if environments.emptyProfiles {
                        importButton
                    } else {
                        configSection
                            .disabled(status?.isSwitchable != true || overviewViewModel.reasserting || isChanging)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 14)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(HomePalette.canvas.ignoresSafeArea())
            .navigationBarHidden(!SidebarLayout.isEnabled(sizeClass))
            .tint(.primary)
            .sheet(isPresented: $showModuleSettings) {
                NavigationSheet(title: "首页模块") {
                    Form {
                        Toggle("实时流量", isOn: $showTraffic)
                        Toggle("连接（入站 / 出站）", isOn: $showConnectionsModule)
                        Toggle("系统代理 / 虚拟网卡", isOn: $showProxyTunModule)
                        Toggle("规则模式", isOn: $showModeModule)
                        Toggle("分组（当前节点）", isOn: $showNodeModule)
                    }
                    .tint(.primary)
                }
            }
            .sheet(isPresented: $showGroupsSheet) {
                NavigationSheet(title: "分组") {
                    WithPerceptionTracking {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(groupViewModel.groups, id: \.tag) { group in
                                    WithPerceptionTracking { groupSection(group) }
                                }
                            }
                            .padding(20)
                        }
                        .background(HomePalette.canvas)
                    }
                }
            }
            .sheet(isPresented: $showConnections) {
                NavigationSheet(title: "连接") {
                    ConnectionListView()
                }
            }
        }

        private var header: some View {
            HStack {
                Text(verbatim: "sing-box")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Spacer()
                Button {
                    showModuleSettings = true
                } label: {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .background(Color.primary.opacity(0.055), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("首页模块")
                .accessibilityIdentifier("home.layout")
            }
            .padding(.horizontal, 6)
        }

        private var statusText: String {
            if environments.extensionProfileLoading || dashboardViewModel.isLoading { return "加载中" }
            if profile == nil { return "请安装 VPN 配置" }
            if environments.emptyProfiles && !isConnected { return "请导入配置" }
            switch status {
            case .connected:
                return "已连接"
            case .connecting:
                return "连接中"
            case .disconnecting:
                return "断开中"
            case .reasserting:
                return "重连中"
            default:
                return "未连接"
            }
        }

        private var serviceControl: some View {
            VStack(spacing: 4) {
                Button {
                    toggleConnection()
                } label: {
                    HomeServiceLabel(
                        status: status ?? .invalid,
                        isChanging: isChanging,
                        needsProfile: environments.emptyProfiles
                    )
                }
                .buttonStyle(.plain)
                .disabled(powerDisabled)
                .accessibilityLabel(Text(verbatim: status?.isConnected == true ? "停止" : "启动"))
                .accessibilityValue(Text(verbatim: statusText))
                .accessibilityIdentifier("home.toggle")
                .frame(maxWidth: .infinity)
                .background {
                    HomeWave(connected: status == .connected)
                        .frame(height: 38)
                        .padding(.horizontal, -14)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .padding(.bottom, 3)
                HStack(spacing: 8) {
                    if status == .connected {
                        Circle().frame(width: 10, height: 10).accessibilityHidden(true)
                    }
                    Text(verbatim: statusText)
                        .font(.title2.bold())
                        .accessibilityIdentifier("home.status")
                }
                Group {
                    if isConnected, let date = profile?.connectedDate {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let seconds = max(0, Int(tick.date.timeIntervalSince(date)))
                            Text(verbatim: String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                                .monospacedDigit()
                                .accessibilityIdentifier("home.duration")
                        }
                    } else if status == .disconnected, !powerDisabled {
                        Text(verbatim: "点击启动")
                    } else {
                        Text(verbatim: "00:00:00").hidden()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }

        private var powerDisabled: Bool {
            if isChanging || status?.isEnabled != true || overviewViewModel.reasserting { return true }
            if status?.isConnected == true { return false }
            return environments.emptyProfiles || dashboardViewModel.isLoading || dashboardViewModel.profileList.isEmpty
        }

        private var trafficCard: some View {
            VStack(spacing: 0) {
                if showTraffic {
                    HomeTrafficPanel(connected: isConnected)
                        .environmentModel(environments.commandClient)
                }
                if showConnectionsModule {
                    if showTraffic { Divider().padding(.horizontal, 14) }
                    connectionsRow
                }
            }
            .monoCard()
        }

        /// 系统代理（左）/ 虚拟网卡（右）一行开关，位于统计下方、规则模式上方
        private var proxyTunRow: some View {
            HStack(spacing: 10) {
                toggleCell(title: "系统代理", isOn: Binding(
                    get: { dashboardViewModel.systemProxyEnabled },
                    set: { newValue in
                        guard dashboardViewModel.systemProxyAvailable else {
                            alert = AlertState(title: "系统代理不可用", message: "当前配置里没有带 set_system_proxy 的 http/mixed 入站，系统代理开不了。虚拟网卡开着时流量照样全走隧道，不影响使用。")
                            return
                        }
                        dashboardViewModel.systemProxyEnabled = newValue
                        guard let profile else { return }
                        Task {
                            await overviewViewModel.setSystemProxyEnabled(newValue, profile: profile)
                            await dashboardViewModel.reloadSystemProxy()
                        }
                    }
                ))
                .disabled(!isConnected)
                .opacity(isConnected ? 1 : 0.5)
                toggleCell(title: "虚拟网卡", isOn: Binding(
                    get: { tunEnabled },
                    set: { newValue in
                        tunEnabled = newValue
                        Task {
                            await SharedPreferences.excludeDefaultRoute.set(!newValue)
                            if let profile, profile.status.isConnected {
                                try? await profile.reloadService()
                            }
                        }
                    }
                ))
            }
        }

        private func toggleCell(title: String, isOn: Binding<Bool>) -> some View {
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Toggle(isOn: isOn) { Text(verbatim: title) }
                    .labelsHidden()
                    .tint(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
            .monoCard(cornerRadius: 16)
        }

        /// 同一行承载连接统计与明细入口，未连接时不展示上一轮的统计。
        private var connectionsRow: some View {
            let ready = isConnected && environments.commandClient.isConnected
            let snapshot = ready ? environments.commandClient.status : nil
            let missing = isConnected ? "—" : "0"
            let inbound = snapshot.map { String($0.connectionsIn) } ?? missing
            let outbound = snapshot.map { String($0.connectionsOut) } ?? missing
            return Button {
                showConnections = true
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("连接", systemImage: "link")
                            .font(.headline)
                        if textSize.isAccessibilitySize {
                            Text(verbatim: "入站 \(inbound)\n出站 \(outbound)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if !textSize.isAccessibilitySize {
                        HStack(spacing: 12) {
                            Text(verbatim: "入站 \(inbound)")
                            Divider().frame(height: 16)
                            Text(verbatim: "出站 \(outbound)")
                        }
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    }
                    if ready { disclosureChevron }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.connections")
            .accessibilityLabel("连接")
            .accessibilityValue(Text(verbatim: "入站 \(inbound)，出站 \(outbound)"))
            .accessibilityHint("查看连接列表")
            .disabled(!ready)
        }

        private var disclosureChevron: some View {
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }

        // MARK: - 模式（clash 模式，配置提供才显示）

        private var modePicker: some View {
            HStack(spacing: 0) {
                ForEach(environments.commandClient.clashModeList, id: \.self) { mode in
                    Button {
                        withAnimation {
                            clashMode = mode
                        }
                        Task {
                            await setClashMode(mode)
                        }
                    } label: {
                        Text(verbatim: modeDisplayName(mode))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(mode == clashMode ? Color.white : Color.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background {
                        if mode == clashMode {
                            Capsule()
                                .fill(Color(white: 0.15))
                                .shadow(color: Color.black.opacity(0.15), radius: 6, y: 3)
                        }
                    }
                }
            }
            .padding(5)
            .frame(minHeight: 60, maxHeight: 60)
            .monoCard(cornerRadius: 16)
        }

        private func modeDisplayName(_ mode: String) -> String {
            switch mode.lowercased() {
            case "rule":
                return "规则"
            case "global":
                return "全局"
            case "direct":
                return "直连"
            default:
                return mode
            }
        }

        private nonisolated func setClashMode(_ newMode: String) async {
            do {
                try CommandTarget.standaloneClient().setClashMode(newMode)
            } catch {
                await MainActor.run {
                    alert = AlertState(action: "set clash mode", error: error)
                }
            }
        }

        // MARK: - 节点列表

        private func summaryLabel(symbol: String, title: String, value: String) -> some View {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 21))
                    .frame(width: 40, height: 40)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(verbatim: value)
                        .font(.headline)
                        .lineLimit(2)
                }
            }
        }

        /// 延迟一列：数字在上、ms 在下；300ms 内绿色，超过黄色
        private func delayColor(_ delay: UInt16) -> Color {
            delay <= 300 ? .green : .yellow
        }

        private func delayColumn(_ delay: UInt16) -> some View {
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: "\(delay)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(delayColor(delay))
                Text(verbatim: "ms")
                    .font(.caption2)
                    .foregroundStyle(delayColor(delay))
            }
            .fixedSize(horizontal: true, vertical: false)
        }

        private func nodeSummary(_ group: Library.OutboundGroup) -> some View {
            let item = group.items.first { $0.tag == group.selected }
            let selected = group.selected.isEmpty ? "选择节点" : group.selected
            return Button {
                showGroupsSheet = true
            } label: {
                HStack(spacing: 10) {
                    summaryLabel(symbol: "square.3.layers.3d", title: "分组", value: selected)
                    Spacer(minLength: 2)
                    if let item, item.urlTestDelay > 0 {
                        delayColumn(item.urlTestDelay)
                    }
                    disclosureChevron
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!environments.commandClient.isConnected)
            .accessibilityIdentifier("home.groups")
            .accessibilityHint("查看分组、切换节点或测速")
            .monoCard()
        }

        /// 配置行：当前配置名 + 编辑源码 + 导入/新增
        private var configSection: some View {
            let current = dashboardViewModel.profileList.first { $0.id == dashboardViewModel.selectedProfileID }
            return VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        profileListExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 12) {
                        summaryLabel(symbol: "doc.text", title: "配置", value: current?.name ?? "选择配置")
                        Spacer(minLength: 4)
                        disclosureChevron
                            .rotationEffect(.degrees(profileListExpanded ? 90 : 0))
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.profile")
                .accessibilityHint("展开配置列表，可切换、编辑或导入配置")
                if profileListExpanded {
                    VStack(spacing: 8) {
                        ForEach(dashboardViewModel.profileList, id: \.id) { item in
                            WithPerceptionTracking { profileRow(item) }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    HStack(spacing: 10) {
                        Button {
                            profileToEdit = current?.origin
                        } label: {
                            Label("编辑源码", systemImage: "chevron.left.forwardslash.chevron.right")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .disabled(current == nil)
                        Button {
                            showNewProfile = true
                        } label: {
                            Label("导入配置", systemImage: "plus.circle")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .monoCard(cornerRadius: 18)
        }

        private var importButton: some View {
            Button {
                showNewProfile = true
            } label: {
                Label("导入配置", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
        }

        /// 下拉式节点选择：默认只显示当前节点一行，点开才列出全部节点，选完自动收起
        private func groupSection(_ group: Library.OutboundGroup) -> some View {
            let isExpanded = expandedGroups.contains(group.tag)
            let selectedItem = group.items.first(where: { $0.tag == group.selected })
            return VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(verbatim: groupViewModel.groups.count > 1 ? group.tag : "选出口")
                        .font(.headline)
                    Spacer()
                    if isExpanded {
                        Button {
                            groupViewModel.performGroupURLTest(group.tag)
                        } label: {
                            if groupViewModel.testingGroups.contains(group.tag) {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text(verbatim: "全部测速")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .disabled(groupViewModel.testingGroups.contains(group.tag))
                        .transition(.opacity)
                    }
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        if isExpanded {
                            expandedGroups.remove(group.tag)
                        } else {
                            expandedGroups.insert(group.tag)
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: selectedItem?.tag ?? group.selected)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(verbatim: selectedItem?.displayType ?? "当前节点")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if let selectedItem, selectedItem.urlTestDelay > 0 {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(verbatim: "\(selectedItem.urlTestDelay)")
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(delayColor(selectedItem.urlTestDelay))
                                Text(verbatim: "ms")
                                    .font(.caption2)
                                    .foregroundStyle(delayColor(selectedItem.urlTestDelay))
                            }
                        }
                        Image(systemName: "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .monoCard(cornerRadius: 18)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(isExpanded ? Color.primary : Color.clear, lineWidth: 1.5)
                )
                if isExpanded {
                    VStack(spacing: 10) {
                        ForEach(group.items, id: \.tag) { item in
                            nodeCard(group: group, item: item)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isExpanded)
        }

        private func nodeCard(group: Library.OutboundGroup, item: Library.OutboundGroupItem) -> some View {
            let isSelected = group.selected == item.tag
            return Button {
                if group.selectable, !isSelected {
                    groupViewModel.selectOutbound(groupTag: group.tag, outboundTag: item.tag)
                }
                withAnimation(.easeInOut(duration: 0.25)) {
                    expandedGroups.remove(group.tag)
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.tag)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(verbatim: item.displayType)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if item.urlTestDelay > 0 {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(verbatim: "\(item.urlTestDelay)")
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(delayColor(item.urlTestDelay))
                            Text(verbatim: "ms")
                                .font(.caption2)
                                .foregroundStyle(delayColor(item.urlTestDelay))
                        }
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.primary)
                        .opacity(isSelected ? 1 : 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .monoCard(cornerRadius: 18)
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(isSelected ? Color.primary : Color.clear, lineWidth: 1.5)
            )
            .animation(.easeOut(duration: 0.12), value: isSelected)
            .contextMenu {
                Button {
                    groupViewModel.performURLTest(item.tag)
                } label: {
                    Label("测这个节点", systemImage: "bolt.fill")
                }
            }
        }

        // MARK: - 开关动作（与原 StartStopButton 相同路径）

        /// 配置行：左滑露出删除按钮，长按也有删除菜单
        private func profileRow(_ item: Library.ProfilePreview) -> some View {
            let offset = swipeOffsets[item.id] ?? 0
            return ZStack(alignment: .trailing) {
                Button(role: .destructive) {
                    deleteProfile(item)
                } label: {
                    Text(verbatim: "删除")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 72)
                        .frame(maxHeight: .infinity)
                }
                .background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 14))
                .opacity(offset == 0 ? 0 : 1)
                Button {
                    if offset == 0 {
                        selectProfile(item)
                    } else {
                        withAnimation { swipeOffsets[item.id] = 0 }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(.secondary)
                        Text(verbatim: item.name)
                            .font(.body.weight(item.id == dashboardViewModel.selectedProfileID ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.primary)
                            .opacity(item.id == dashboardViewModel.selectedProfileID ? 1 : 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .monoCard(cornerRadius: 14)
                .offset(x: offset)
                .gesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            swipeOffsets[item.id] = min(0, max(-72, value.translation.width))
                        }
                        .onEnded { value in
                            withAnimation(.easeOut(duration: 0.2)) {
                                swipeOffsets[item.id] = value.translation.width < -36 ? -72 : 0
                            }
                        }
                )
                .contextMenu {
                    Button {
                        renameText = item.name
                        renameTarget = item
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    if item.type == .remote {
                        Button {
                            syncProfile(item)
                        } label: {
                            Label("同步", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    Button(role: .destructive) {
                        deleteProfile(item)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            .clipped()
        }

        private func renameProfile(_ item: Library.ProfilePreview, to newName: String) {
            let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != item.name else { return }
            Task {
                do {
                    let profile = item.origin
                    profile.name = name
                    _ = try await ProfileManager.update(profile)
                    environments.profileUpdate.send()
                    await dashboardViewModel.reload()
                } catch {
                    alert = AlertState(action: "rename profile", error: error)
                }
            }
        }

        private func syncProfile(_ item: Library.ProfilePreview) {
            Task {
                do {
                    try await item.origin.updateRemoteProfile()
                    environments.profileUpdate.send()
                    await dashboardViewModel.reload()
                } catch {
                    alert = AlertState(action: "update remote profile", error: error)
                }
            }
        }

        private func deleteProfile(_ item: Library.ProfilePreview) {
            swipeOffsets[item.id] = nil
            // 删的是正在用的配置且连着，先停隧道再删（只剩一个也允许删）
            if item.id == dashboardViewModel.selectedProfileID, isConnected, let profile {
                Task { try? await profile.stop() }
            }
            dashboardViewModel.profileList.removeAll { $0.id == item.id }
            Task {
                do {
                    _ = try await ProfileManager.delete([item.origin])
                    environments.emptyProfiles = dashboardViewModel.profileList.isEmpty
                    environments.profileUpdate.send()
                    await dashboardViewModel.reload()
                } catch {
                    alert = AlertState(action: "delete profile", error: error)
                }
            }
        }

        private func selectProfile(_ item: Library.ProfilePreview) {
            withAnimation(.easeInOut(duration: 0.25)) {
                profileListExpanded = false
            }
            guard item.id != dashboardViewModel.selectedProfileID, let profile else { return }
            overviewViewModel.reasserting = true
            dashboardViewModel.selectedProfileID = item.id
            Task {
                await overviewViewModel.switchProfile(item.id, profile: profile, environments: environments)
            }
        }

        private func toggleConnection() {
            guard !powerDisabled, let profile else { return }
            let target = !profile.status.isConnected
            isChanging = true
            Task { @MainActor in
                defer { isChanging = false }
                await switchProfile(profile, target)
            }
        }

        private nonisolated func switchProfile(_ profile: ExtensionProfile, _ isEnabled: Bool) async {
            do {
                if isEnabled {
                    await MainActor.run { isStarting = true }
                    try await profile.start()
                } else {
                    try await profile.stop()
                }
            } catch {
                await MainActor.run {
                    isStarting = false
                    alert = AlertState(action: isEnabled ? "start service" : "stop service", error: error)
                }
            }
        }
    }

    private enum HomePalette {
        static let canvas = Color(uiColor: UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? 0.055 : 0.943, alpha: 1)
        })
        static let surface = Color(uiColor: UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? 0.12 : 1, alpha: 1)
        })
    }

    private extension View {
        func monoCard(cornerRadius: CGFloat = 18) -> some View {
            self.frame(maxWidth: .infinity, alignment: .leading)
                .background(HomePalette.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.045), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.035), radius: 3, y: 2)
        }
    }

    private struct HomeServiceLabel: View {
        @Environment(\.colorScheme) private var scheme
        let status: NEVPNStatus
        let isChanging: Bool
        let needsProfile: Bool

        var body: some View {
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                Circle().strokeBorder(Color.primary.opacity(0.19), lineWidth: 0.75)
                    .padding(7)
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.03)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().strokeBorder(Color.white.opacity(scheme == .dark ? 0.45 : 0.12)))
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
                    .padding(14)
                if isChanging || status == .disconnecting {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: status.isConnected ? "stop.fill" : "play.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: status.isConnected ? 0 : 1.5)
                }
            }
            .frame(width: 100, height: 100)
            .contentShape(Circle())
            .opacity((needsProfile && !status.isConnected) || status == .invalid ? 0.42 : 1)
        }
    }

    // Draw the lines outside the button's hit region. They never obscure the icon.
    private struct HomeWave: View {
        let connected: Bool
        @State private var spread: CGFloat = 1

        var body: some View {
            GeometryReader { proxy in
                Canvas { context, size in
                    for index in -5 ... 5 {
                        // 未连接保持原样；连接后灰线向两边扩散开（振幅放大、线距拉开）
                        let amplitude = CGFloat(index) * 2.25 * spread
                        let center = size.height / 2
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: center + amplitude))
                        line.addCurve(
                            to: CGPoint(x: size.width, y: center + amplitude),
                            control1: CGPoint(x: size.width * 0.32, y: center - amplitude * 1.45),
                            control2: CGPoint(x: size.width * 0.68, y: center - amplitude * 1.45)
                        )
                        let fade = 1 - abs(CGFloat(index)) / 7
                        context.stroke(line, with: .color(Color.primary.opacity(0.13 * fade * (connected ? 1.6 : 1))), lineWidth: 0.55)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .onAppear { spread = connected ? 1.55 : 1 }
            .onChangeCompat(of: connected) { value in
                withAnimation(.easeInOut(duration: 0.9)) {
                    spread = value ? 1.55 : 1
                }
            }
        }
    }

    @MainActor
    private struct HomeTrafficPanel: View {
        @EnvironmentModel private var client: Library.CommandClient
        @Environment(\.dynamicTypeSize) private var textSize
        @State private var showTotals = false
        private let cards: [DashboardCard] = [.downloadTraffic, .uploadTraffic]
        let connected: Bool

        private var hasData: Bool {
            connected && client.isConnected && client.status?.trafficAvailable == true
        }

        private func metric(_ direction: DashboardCard) -> some View {
            let down = direction == .downloadTraffic
            let speed: Double?
            if !connected {
                speed = 0
            } else if hasData, let status = client.status {
                speed = Double(down ? status.downlink : status.uplink)
            } else {
                speed = nil
            }
            let parts = Self.units(speed)
            return VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: down ? "arrow.down" : "arrow.up")
                        .font(.headline.bold())
                        .foregroundColor(down ? .primary : .secondary)
                        .accessibilityHidden(true)
                    Text(down ? LocalizedStringKey("Download") : LocalizedStringKey("Upload"))
                        .font(.subheadline.weight(.medium))
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: parts.number)
                        .font(.title.bold()).monospacedDigit()
                    Text(verbatim: parts.unit)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.67)
                if showTotals, hasData, let status = client.status {
                    Text(verbatim: formatBytes(down ? status.downlinkTotal : status.uplinkTotal))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private static func units(_ speed: Double?) -> (number: String, unit: String) {
            guard let speed, speed.isFinite else { return ("—", "") }
            guard speed > 0 else { return ("0", "KB/s") }
            let labels = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
            var value = speed
            var index = 0
            while value >= 1000 && index < labels.count - 1 {
                index += 1
                value /= 1000
            }
            let digits = index == 0 || value >= 100 ? 0 : (value >= 10 ? 1 : 2)
            return (String(format: "%.*f", digits, value), labels[index])
        }

        @ViewBuilder private var metrics: some View {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(cards) { card in
                        WithPerceptionTracking { metric(card) }
                    }
                }
            } else {
                HStack(spacing: 14) {
                    if let first = cards.first {
                        metric(first)
                    }
                    if cards.count > 1 {
                        Divider().frame(height: 56)
                        metric(cards[1])
                    }
                }
            }
        }

        var body: some View {
            WithPerceptionTracking {
                let available = hasData
                let download = available && cards.contains(.downloadTraffic) ? client.downlinkHistory : []
                let upload = available && cards.contains(.uploadTraffic) ? client.uplinkHistory : []
                VStack(spacing: 0) {
                    Button {
                        if available { showTotals.toggle() }
                    } label: {
                        VStack(spacing: 8) {
                            metrics.padding(.horizontal, 6)
                            HomeTrafficGraph(download: download, upload: upload)
                                .frame(height: 76)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(verbatim: "轻点查看累计流量"))
                }
                .padding(.horizontal, 14)
                .onChangeCompat(of: connected) { if !$0 { showTotals = false } }
            }
        }
    }

    private struct HomeTrafficGraph: View {
        let download: [CGFloat]
        let upload: [CGFloat]

        var body: some View {
            Canvas { context, size in
                let peak = max(download.max() ?? 0, upload.max() ?? 0)
                guard peak > 0, peak.isFinite else {
                    var baseline = Path()
                    baseline.move(to: CGPoint(x: 0, y: size.height / 2))
                    baseline.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    context.stroke(baseline, with: .color(.secondary), lineWidth: 1)
                    return
                }
                // Both series use the same scale and the real 30-sample command history.
                draw(download, color: .primary, peak: peak, size: size, context: &context)
                draw(upload, color: .gray, peak: peak, size: size, context: &context)
            }
        }

        private func draw(_ data: [CGFloat], color: Color, peak: CGFloat, size: CGSize,
                          context: inout GraphicsContext) {
            guard data.count > 1 else { return }
            let step = size.width / CGFloat(data.count - 1)
            let floorY = size.height - 3
            var curve = Path()
            var previous = CGPoint.zero
            for (index, sample) in data.enumerated() {
                let level = sample.isFinite ? min(1, max(0, sample / peak)) : 0
                let next = CGPoint(x: CGFloat(index) * step, y: floorY - level * (size.height - 10))
                if index == 0 {
                    curve.move(to: next)
                } else {
                    let mid = (previous.x + next.x) / 2
                    curve.addCurve(to: next, control1: CGPoint(x: mid, y: previous.y),
                                   control2: CGPoint(x: mid, y: next.y))
                }
                previous = next
            }
            var area = curve
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            let gradient = Gradient(colors: [color.opacity(0.17), color.opacity(0.012)])
            context.fill(area, with: .linearGradient(gradient, startPoint: .zero,
                                                    endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(curve, with: .color(color),
                           style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        }
    }
#endif
