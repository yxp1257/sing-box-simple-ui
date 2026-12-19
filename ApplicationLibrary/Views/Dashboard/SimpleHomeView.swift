#if os(iOS)
    import Libbox
    import Library
    import NetworkExtension
    import Perception
    import SwiftUI

    /// 简洁首页（自签版新增）：一屏说清连没连、走哪个出口、延迟多少。
    /// 数据全部复用现有环境对象与 ViewModel，不新增核心逻辑：
    /// - 开关/状态：ExtensionEnvironments.extensionProfile（ExtensionProfile.start/stop）
    /// - 节点/切换/测速：GroupListViewModel + environments.commandClient.groups
    /// - 速率：environments.commandClient.status（Libbox StatusMessage）
    /// - 模式：environments.commandClient.clashMode / clashModeList（配置里有 clash 模式才显示）
    @MainActor
    public struct SimpleHomeView: View {
        @Environment(\.scenePhase) private var scenePhase
        @EnvironmentModel private var environments: ExtensionEnvironments
        @StateModel private var groupViewModel = GroupListViewModel()
        // 复用原仪表盘的 ViewModel 加载配置列表（负责设置 environments.emptyProfiles）
        @StateModel private var dashboardViewModel = DashboardViewModel()
        @State private var alert: AlertState?
        @State private var isStarting = false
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
                    if isStarting {
                        if status == .disconnected {
                            isStarting = false
                        } else if status?.isConnectedStrict == true {
                            isStarting = false
                            environments.commandClient.connect()
                        }
                    }
                    if status?.isConnected == true {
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

        private var isBusy: Bool {
            status == .connecting || status == .disconnecting || status == .reasserting
        }

        /// 当前出口：第一个可选择分组的已选节点；没有分组时为 nil
        private var currentGroup: Library.OutboundGroup? {
            groupViewModel.groups.first(where: { $0.selectable }) ?? groupViewModel.groups.first
        }

        private var currentItem: Library.OutboundGroupItem? {
            guard let group = currentGroup else { return nil }
            return group.items.first(where: { $0.tag == group.selected })
        }

        // MARK: - 页面

        private var homeContent: some View {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    powerStatsRow
                    if isConnected, showConnectionsModule {
                        connectionsRow
                    }
                    if showProxyTunModule {
                        proxyTunRow
                    }
                    if showModeModule, isConnected, environments.commandClient.clashModeList.count > 1 {
                        modePicker
                    }
                    if showNodeModule {
                        nodeSection
                    }
                    if profile != nil, !environments.emptyProfiles {
                        configSection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showModuleSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $showModuleSettings) {
                NavigationSheet(title: "首页模块") {
                    Form {
                        Toggle("连接数", isOn: $showConnectionsModule)
                        Toggle("系统代理 / 虚拟网卡", isOn: $showProxyTunModule)
                        Toggle("规则模式", isOn: $showModeModule)
                        Toggle("节点", isOn: $showNodeModule)
                    }
                }
                .presentationDetents([.medium])
            }
        }

        private var header: some View {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "sing-box")
                        .font(.title2.weight(.bold))
                    Text(verbatim: "点开关连接，点节点换出口")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                statusPill
            }
        }

        private var statusPill: some View {
            HStack(spacing: 6) {
                Circle()
                    .fill(isConnected ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(verbatim: statusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isConnected ? Color.green : Color.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassCard(cornerRadius: 999)
        }

        private var statusText: String {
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

        /// 小绿点靠左，下载/上传上下两格与绿点平行，标题在下方居中
        private var powerStatsRow: some View {
            HStack(alignment: .center, spacing: 16) {
                VStack(spacing: 10) {
                    powerButton
                    Text(verbatim: powerTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(verbatim: powerSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 10) {
                    statCell(title: "下载", value: downloadText)
                    statCell(title: "上传", value: uploadText)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 8)
        }

        private var powerButton: some View {
                Button {
                    toggleConnection()
                } label: {
                    ZStack {
                        Circle()
                            .fill(powerGradient)
                            .frame(width: 96, height: 96)
                            .shadow(
                                color: (isConnected ? Color.green : Color.gray).opacity(0.35),
                                radius: 16, x: 0, y: 8
                            )
                        if isBusy {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .scaleEffect(1.4)
                        } else {
                            Image(systemName: "power")
                                .font(.system(size: 36, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(powerDisabled)
                .opacity(powerDisabled ? 0.5 : 1)
        }

        private var powerGradient: LinearGradient {
            if isConnected {
                return LinearGradient(
                    colors: [Color(red: 0.11, green: 0.73, blue: 0.33), Color(red: 0.03, green: 0.54, blue: 0.42)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
            return LinearGradient(
                colors: [Color(red: 0.55, green: 0.58, blue: 0.65), Color(red: 0.38, green: 0.42, blue: 0.51)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }

        private var powerDisabled: Bool {
            profile == nil || environments.emptyProfiles || status?.isEnabled != true
        }

        private var powerTitle: String {
            if environments.extensionProfileLoading {
                return "加载中"
            }
            if profile == nil {
                return "还没安装 VPN 配置"
            }
            if environments.emptyProfiles {
                return "还没有配置文件"
            }
            if isConnected {
                return currentItem?.tag ?? "已连接"
            }
            switch status {
            case .connecting:
                return "连接中…"
            case .disconnecting:
                return "断开中…"
            case .reasserting:
                return "重连中…"
            default:
                return "点一下连接"
            }
        }

        private var powerSubtitle: String {
            if profile == nil {
                return "先点下面按钮安装 VPN 配置，再导入你的配置或订阅"
            }
            if environments.emptyProfiles {
                return "点下面「导入配置」按钮，导入你的配置或订阅"
            }
            if isConnected {
                return "当前出口"
            }
            if let item = currentItem {
                return "上次使用 \(item.tag)"
            }
            return "连接后这里会显示当前出口"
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
            HStack {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: isOn)
                    .labelsHidden()
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64)
            .glassCard(cornerRadius: 16)
        }

        private var statsRow: some View {
            HStack(spacing: 10) {
                statCell(title: "下载", value: downloadText)
                statCell(title: "上传", value: uploadText)
            }
        }

        private func statCell(title: String, value: String) -> some View {
            VStack(spacing: 4) {
                Text(verbatim: value)
                    .font(.headline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(verbatim: title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .glassCard(cornerRadius: 16)
        }

        /// 入站/出站连接数（原版 Connections 卡），点开看连接列表
        private var connectionsRow: some View {
            Button {
                showConnections = true
            } label: {
                HStack(spacing: 0) {
                    connectionCell(title: "入站连接", count: environments.commandClient.status.map { "\($0.connectionsIn)" })
                    Divider()
                        .frame(height: 28)
                    connectionCell(title: "出站连接", count: environments.commandClient.status.map { "\($0.connectionsOut)" })
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 14)
                }
                .frame(minHeight: 56, maxHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .glassCard(cornerRadius: 16)
            .sheet(isPresented: $showConnections) {
                NavigationSheet(title: "连接") {
                    ConnectionListView()
                }
            }
        }

        private func connectionCell(title: String, count: String?) -> some View {
            VStack(spacing: 1) {
                Text(verbatim: count ?? "—")
                    .font(.headline.monospacedDigit())
                Text(verbatim: title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }

        private var downloadText: String {
            guard isConnected, let message = environments.commandClient.status, message.trafficAvailable else {
                return "—"
            }
            return "↓ \(formatBytes(message.downlink))/s"
        }

        private var uploadText: String {
            guard isConnected, let message = environments.commandClient.status, message.trafficAvailable else {
                return "—"
            }
            return "↑ \(formatBytes(message.uplink))/s"
        }

        private var delayText: String {
            guard isConnected, let item = currentItem, item.urlTestDelay > 0 else {
                return "—"
            }
            return "\(item.urlTestDelay) ms"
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
                            RoundedRectangle(cornerRadius: 12)
                                .fill(LinearGradient(colors: [Color(red: 0.11, green: 0.73, blue: 0.33), Color(red: 0.03, green: 0.54, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .shadow(color: Color.green.opacity(0.35), radius: 6, y: 3)
                        }
                    }
                }
            }
            .padding(4)
            .frame(minHeight: 64, maxHeight: 64)
            .glassCard(cornerRadius: 16)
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

        @ViewBuilder
        private var nodeSection: some View {
            if environments.extensionProfileLoading {
                ProgressView()
                    .padding(.top, 12)
            } else if profile == nil {
                VStack(spacing: 12) {
                    emptyText("第一次用先安装 VPN 配置，系统会弹窗让你允许。")
                    InstallProfileButton {
                        await environments.reload()
                    }
                    importButton
                }
            } else if environments.emptyProfiles {
                VStack(spacing: 12) {
                    emptyText("还没有配置文件。点下面按钮导入你的 sing-box 配置或订阅，导入后回到这里点开关连接。")
                    importButton
                }
            } else if !isConnected {
                emptyText("未连接。点上面的开关连接后，这里会列出节点，点哪个换哪个。")
            } else if groupViewModel.groups.isEmpty {
                emptyText("已连接，但配置里没有可切换的节点分组。")
            } else {
                // 首页只显示当前出口一行，分组列表收进二级菜单（点开才显示）
                Button {
                    showGroupsSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: "节点")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(verbatim: "点这里换出口 · 共 \(groupViewModel.groups.count) 个分组")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if let currentItem, currentItem.urlTestDelay > 0 {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(verbatim: "\(currentItem.urlTestDelay)")
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(currentItem.delayColor)
                                Text(verbatim: "ms")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 64, maxHeight: 64)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glassCard(cornerRadius: 18)
                .sheet(isPresented: $showGroupsSheet) {
                    NavigationSheet(title: "选出口") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(groupViewModel.groups, id: \.tag) { group in
                                    groupSection(group)
                                }
                            }
                            .padding(20)
                        }
                        .background(Color(uiColor: .systemGroupedBackground))
                    }
                }
            }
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
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text.fill")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "配置")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(verbatim: "\(current?.name ?? "无") · 点这里切换/删除配置文件")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(profileListExpanded ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if profileListExpanded {
                    VStack(spacing: 8) {
                        ForEach(dashboardViewModel.profileList, id: \.id) { item in
                            profileRow(item)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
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
            .padding(16)
            .glassCard(cornerRadius: 18)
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

        private func emptyText(_ text: String) -> some View {
            Text(verbatim: text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .padding(.horizontal, 12)
                .glassCard(cornerRadius: 16)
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
                                    .foregroundStyle(selectedItem.delayColor)
                                Text(verbatim: "ms")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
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
                .glassCard(cornerRadius: 18)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(isExpanded ? Color.accentColor : Color.clear, lineWidth: 1.5)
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
                                .foregroundStyle(item.delayColor)
                            Text(verbatim: "ms")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .opacity(isSelected ? 1 : 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .glassCard(cornerRadius: 18)
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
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

        /// 配置行：左滑露出红色删除按钮，长按也有删除菜单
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
                .background(Color.red, in: RoundedRectangle(cornerRadius: 14))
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
                            .foregroundStyle(Color.accentColor)
                            .opacity(item.id == dashboardViewModel.selectedProfileID ? 1 : 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glassCard(cornerRadius: 14)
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
            dashboardViewModel.selectedProfileID = item.id
            Task {
                await overviewViewModel.switchProfile(item.id, profile: profile, environments: environments)
            }
        }

        private func toggleConnection() {
            guard let profile else { return }
            let target = !(status?.isConnected ?? false)
            Task {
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

    /// 玻璃质感卡片：iOS 26 用系统 Liquid Glass，旧系统用白底+细边+轻阴影
    private struct GlassCardModifier: ViewModifier {
        let cornerRadius: CGFloat
        @Environment(\.colorScheme) private var colorScheme

        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            } else {
                content
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .fill(colorScheme == .dark ? Color(white: 0.13) : Color.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.05), radius: 10, x: 0, y: 4)
            }
        }
    }

    private extension View {
        func glassCard(cornerRadius: CGFloat) -> some View {
            modifier(GlassCardModifier(cornerRadius: cornerRadius))
        }
    }
#endif
