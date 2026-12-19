import SwiftUI

public struct ConversationListView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    /// iPad: whether the conversation list column is shown next to the chat.
    @State private var showSidebar = true
    @State private var selectedMainTab: AGMainTab = .sessions
    @State private var settings = AppSettings.shared
    @State private var viewModel = ConversationListViewModel()
    @State private var showSettings = false
    @State private var showQRScanner = false
    @State private var showManualInput = false
    @State private var showNewConversation = false
    @State private var pendingCreatedConversation: ConversationItem? = nil
    @State private var showAccountQuota = false
    @State private var showBackgroundTasksSheet = false
    @State private var navigationPath: [ConversationItem] = []
    @State private var shareInbox = ShareInbox.shared
    @State private var pendingShareItem: ConversationItem? = nil
    
    @State private var conversationToDelete: ConversationItem?
    @State private var showDeleteConfirm = false
    @State private var conversationToPin: ConversationItem?
    @State private var showPinConfirm = false
    @State private var conversationToRename: ConversationItem?
    @State private var renameText = ""
    @State private var showRenameAlert = false
    @State private var conversationToMoveProject: ConversationItem? = nil
    @State private var showArchivedProjectsSheet: Bool = false
    @State private var desktopWorkbenchTargetCascadeID: String? = nil
    @State private var draftsVersion: Int = 0
    private let audioRecorder = AudioRecorderManager.shared
    @State private var pendingPairing: PairingInfo?
    @State private var showPairingConfirm = false
    @State private var pairingErrorMessage: String?
    @State private var isPairingInProgress = false
    
    @State private var easterEggTapCount: Int = 0
    @State private var lastEasterEggTapTime: Date = .distantPast
    @State private var showEasterEgg = false
    @State private var firstCardPeekOffset: CGFloat = 0
    
    public init() {
        _ = SwipeActionAdjuster.activateOnce
        ShareInbox.shared.cleanupStale()
    }
    
    private func handleEasterEggTap() {
        guard !showEasterEgg else { return }
        let now = Date()
        if now.timeIntervalSince(lastEasterEggTapTime) > 2.0 {
            easterEggTapCount = 1
        } else {
            easterEggTapCount += 1
        }
        lastEasterEggTapTime = now
        
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        
        if easterEggTapCount >= 10 {
            easterEggTapCount = 0
            let notification = UINotificationFeedbackGenerator()
            notification.notificationOccurred(.success)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                showEasterEgg = true
            }
        }
    }
    
    public var body: some View {
        ZStack {
            if !settings.isPaired && !isPairingInProgress {
                OnboardingGuideView(
                    onScanTapped: { showQRScanner = true },
                    onManualInputTapped: { showManualInput = true },
                    onDemoTapped: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        settings.enterDemoMode()
                        // onAppear already ran for the onboarding page; load the demo data now.
                        viewModel.startAutoRefresh()
                        Task {
                            await viewModel.fetchConversations()
                            await ProjectCacheManager.shared.fetchAndCacheProjects()
                            await WorkflowTemplateStore.shared.refresh()
                        }
                    },
                    onEasterEggTap: handleEasterEggTap
                )
                // Keep the welcome page readable on wide iPad screens.
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            } else if usesDesktopWorkbench {
                DesktopWorkbenchView(
                    targetCascadeID: desktopWorkbenchTargetCascadeID,
                    onConsumeTargetCascadeID: { desktopWorkbenchTargetCascadeID = nil },
                    onExitToNative: { settings.tabletDesktopWorkbenchEnabled = false },
                    onOpenSettings: { showSettings = true }
                )
            } else if usesSplitLayout {
                splitLayout
            } else {
                NavigationStack(path: $navigationPath) {
                    iPhoneTabbedRootView
                        .navigationDestination(for: ConversationItem.self) { item in
                            chatDestination(for: item)
                        }
                }
            }
            
            if showEasterEgg {
                EasterEggModalView(isPresented: $showEasterEgg)
                    .zIndex(999)
            }
        }
        .sheet(isPresented: $showManualInput) {
            ManualPairingSheet { info in
                startPairing(info: info)
            }
        }
        .sheet(isPresented: $showQRScanner) {
            QRScannerView { info in
                startPairing(info: info)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showNewConversation, onDismiss: {
            if let item = pendingCreatedConversation {
                pendingCreatedConversation = nil
                openConversation(item)
            }
        }) {
            NewConversationSheet(onSelectProject: { project in
                let session = CacheManager.shared.createLocalDraftSession(project: project)
                pendingCreatedConversation = session.toConversationItem()
                showNewConversation = false
            })
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAccountQuota) {
            AccountQuotaSheet(
                quotaResponse: $viewModel.quotaResponse,
                tokenHistory: viewModel.tokenHistory,
                isLoadingTokenHistory: viewModel.isLoadingTokenHistory,
                onLoadTokenHistory: { force in
                    await viewModel.fetchTokenHistory(force: force)
                },
                onSwitch: { id in
                    try await viewModel.switchCockpitAccount(id: id)
                },
                onClaimBankedReset: { resetId, requestId in
                    _ = try await viewModel.claimBankedQuotaReset(resetId: resetId, requestId: requestId)
                },
                onRefresh: {
                    try await viewModel.refreshCockpitQuotas()
                },
                onLazyRefresh: {
                    try? await viewModel.refreshCockpitQuotas(lazy: true)
                },
                onAppearFetch: {
                    await viewModel.fetchQuotas(force: true)
                },
                enableSwitchButton: true,
                linkMonitor: viewModel.linkMonitor
            )
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $conversationToMoveProject) { conv in
            MoveConversationProjectPickerSheet(conversation: conv) { targetProjectId in
                Task {
                    _ = await viewModel.moveConversationToProject(item: conv, targetProjectId: targetProjectId)
                }
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showArchivedProjectsSheet) {
            ArchivedProjectsManagerSheet(viewModel: viewModel)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBackgroundTasksSheet) {
            McpSkillsSheet(
                initialTab: .tasks,
                currentConversationId: navigationPath.last?.id,
                onSelectConversation: { targetId in
                    openConversationById(targetId)
                },
                onTasksChanged: { updated in
                    viewModel.updateGlobalBackgroundTasks(updated)
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .alert("重命名会话", isPresented: $showRenameAlert) {
            TextField("输入新标题", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let item = conversationToRename {
                    Task {
                        await viewModel.renameConversation(item: item, newTitle: renameText)
                    }
                }
            }
        }
        .alert("提示", isPresented: Binding(
            get: { viewModel.errorMessage != nil && !viewModel.conversations.isEmpty },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("确定") { viewModel.errorMessage = nil }
        } message: {
            if let msg = viewModel.errorMessage {
                Text(msg)
            }
        }
        .confirmationDialog(
            "确认配对网关",
            isPresented: $showPairingConfirm,
            titleVisibility: .visible
        ) {
            Button("配对") {
                Task { await confirmPendingPairing() }
            }
            Button("取消", role: .cancel) {
                pendingPairing = nil
            }
        } message: {
            Text(pendingPairingConfirmText)
        }
        .alert("配对失败", isPresented: Binding(
            get: { pairingErrorMessage != nil },
            set: { if !$0 { pairingErrorMessage = nil } }
        )) {
            Button("确定") { pairingErrorMessage = nil }
        } message: {
            if let msg = pairingErrorMessage {
                Text(msg)
            }
        }
        .onAppear {
            viewModel.reloadFromCache()
            let openCount = UserDefaults.standard.integer(forKey: "conversation_list_open_count") + 1
            UserDefaults.standard.set(openCount, forKey: "conversation_list_open_count")
            let hasSeenSwipe = UserDefaults.standard.bool(forKey: "has_seen_swipe_gesture_hint")
            if openCount >= 2 && !hasSeenSwipe {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    guard !viewModel.filteredConversations.isEmpty else { return }
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                        firstCardPeekOffset = -24
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.76)) {
                            firstCardPeekOffset = 0
                        }
                        UserDefaults.standard.set(true, forKey: "has_seen_swipe_gesture_hint")
                    }
                }
            }
            if settings.isPaired {
                viewModel.startAutoRefresh()
                Task {
                    await viewModel.fetchConversations(isBackgroundPoll: !viewModel.conversations.isEmpty)
                }
                Task {
                    await ProjectCacheManager.shared.fetchAndCacheProjects()
                }
                Task {
                    await CacheManager.shared.fetchAndCacheMcpAndSkills()
                }
                PushNotificationManager.shared.syncAllTokensIfPaired()
            }
            handleShareExtensionHandoff()
            if let pendingRoute = PushNotificationManager.shared.consumePendingRoute() {
                handleNotificationRoute(pendingRoute)
            }
            PushNotificationManager.shared.hasBlockingModalPresented = hasBlockingModalPresented
        }
        .onChange(of: navigationPath) { _, newPath in
            let viewingId = newPath.last?.id
            PushNotificationManager.shared.activeViewingCascadeId = viewingId
            if let viewingId, !viewingId.isEmpty {
                PushNotificationManager.shared.clearDeliveredNotifications(for: viewingId)
            }
        }
        .onChange(of: hasBlockingModalPresented) { _, isBlocked in
            PushNotificationManager.shared.hasBlockingModalPresented = isBlocked
        }
        .onDisappear {
            viewModel.stopAutoRefresh()
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChange(newPhase)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            handleAppDidBecomeActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            viewModel.stopAutoRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .deviceTokenRevoked)) { _ in
            handleTokenRevoked()
        }
        .onReceive(NotificationCenter.default.publisher(for: .conversationDraftChanged)) { _ in
            draftsVersion += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .conversationDraftDeleted)) { notif in
            draftsVersion += 1
            if let draftId = notif.object as? String {
                viewModel.conversations.removeAll(where: { $0.id == draftId })
            }
            viewModel.reloadFromCache()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openNotificationRoute)) { notif in
            if let route = notif.object as? PushNotificationManager.NotificationRoute {
                handleNotificationRoute(route)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openConversationFromTaskCenter)) { notif in
            if let targetId = notif.object as? String {
                openConversationById(targetId)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openConversationById)) { notif in
            if let targetId = notif.object as? String, !targetId.isEmpty {
                openConversationById(targetId)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .startNewSessionForWorkspace)) { notif in
            dismissAllModals()
            let wsName = (notif.object as? String) ?? ""
            let cachedProjects = ProjectCacheManager.shared.loadProjects()
            let project = cachedProjects.first(where: { !$0.isPureChat && ($0.name == wsName || $0.displayName == wsName) }) ?? ProjectItem.pureChat
            let session = CacheManager.shared.createLocalDraftSession(project: project)
            navigationPath = [session.toConversationItem()]
        }
        .onOpenURL { url in
            if url.isFileURL {
                handleSharedFile(url)
            } else {
                handleDeepLink(url)
            }
        }
        .onChange(of: settings.selectedQuotaBucket) { _, _ in
            viewModel.publishQuotaToWidget()
        }
        .sheet(isPresented: $shareInbox.showSheet, onDismiss: {
            if let item = pendingShareItem {
                pendingShareItem = nil
                navigationPath = [item]
            }
        }) {
            ShareTargetSheet(
                inbox: shareInbox,
                conversations: viewModel.visibleConversations,
                currentConversationId: navigationPath.last?.id,
                onSelectProject: { project in
                    let session = CacheManager.shared.createLocalDraftSession(project: project)
                    let item = session.toConversationItem()
                    pendingShareItem = item
                    shareInbox.deliver(to: item.id)
                },
                onSelectConversation: { item in
                    // Already open: the chat picks the files up itself; otherwise open it after the sheet closes.
                    if navigationPath.last?.id != item.id { pendingShareItem = item }
                    shareInbox.deliver(to: item.id)
                }
            )
        }
        .overlay(alignment: .bottom) {
            if shareInbox.hasStagedContent && !shareInbox.showSheet && navigationPath.isEmpty && settings.isPaired {
                let fileCount = shareInbox.files.count
                let hasText = !(shareInbox.sharedText?.isEmpty ?? true)
                let pillTitle: String = {
                    if fileCount > 0 && hasText {
                        return String(localized: "文本与 \(fileCount) 个文件待投递 · 选择去向")
                    }
                    if hasText {
                        return String(localized: "分享文本待投递 · 选择去向")
                    }
                    return String(localized: "\(fileCount) 个文件待投递 · 选择去向")
                }()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    shareInbox.showSheet = true
                } label: {
                    HStack(spacing: 7) {
                        AGLinearIcon(fileCount > 0 ? .paperclip : .chat, size: 13.5, color: .white, lineWidth: 2.1)
                        Text(pillTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                        AGLinearIcon(.chevronRight, size: 12, color: .white.opacity(0.85), lineWidth: 2.1)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10.5)
                    .background(Capsule().fill(AGPalette.accentFill(colorScheme)))
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.16), radius: 10, x: 0, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.bottom, usesSplitLayout ? 76 : 92)
            }
        }
    }
    
    // MARK: - Layout (iPhone stack / iPad split)
    
    /// Regular width (iPad full screen, large Stage Manager windows) gets the two-column layout;
    /// iPhone and compact iPad windows (Slide Over, narrow Split View) keep the push navigation.
    private var usesSplitLayout: Bool { horizontalSizeClass == .regular }

    /// iPad opt-in full Desktop Workbench view (enabled in System tab or iPad toolbar).
    private var usesDesktopWorkbench: Bool {
        settings.isPaired && !settings.isDemoMode && usesSplitLayout && settings.tabletDesktopWorkbenchEnabled && !isPairingInProgress
    }
    
    private var selectedConversationID: String? { navigationPath.last?.id }
    
    /// Opens a conversation: replaces the detail on iPad, pushes on iPhone.
    private func compatBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.red)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 13.5))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.red.opacity(0.35), lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
    
    private var hasBlockingModalPresented: Bool {
        showSettings
            || showAccountQuota
            || showBackgroundTasksSheet
            || showNewConversation
            || showQRScanner
            || showManualInput
            || shareInbox.showSheet
            || showEasterEgg
            || conversationToMoveProject != nil
            || showArchivedProjectsSheet
    }

    private static func activeRootViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow)?.rootViewController
        ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController
    }

    private static func activePresentedViewController() -> UIViewController? {
        guard let presented = activeRootViewController()?.presentedViewController,
              !presented.isBeingDismissed else { return nil }
        return presented
    }

    private static func dismissRemainingPresentedViewControllerIfNeeded(matching target: UIViewController) {
        let targetID = ObjectIdentifier(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard let root = activeRootViewController(),
                  let current = root.presentedViewController,
                  ObjectIdentifier(current) == targetID,
                  !current.isBeingDismissed else { return }
            root.dismiss(animated: true)
        }
    }

    @discardableResult
    private func dismissAllModals(excludingQuota: Bool = false) -> Bool {
        var hadModal = false
        if showSettings { showSettings = false; hadModal = true }
        if !excludingQuota && showAccountQuota { showAccountQuota = false; hadModal = true }
        if showBackgroundTasksSheet { showBackgroundTasksSheet = false; hadModal = true }
        if showNewConversation {
            pendingCreatedConversation = nil
            showNewConversation = false
            hadModal = true
        }
        if showQRScanner { showQRScanner = false; hadModal = true }
        if showManualInput { showManualInput = false; hadModal = true }
        if shareInbox.showSheet {
            pendingShareItem = nil
            shareInbox.showSheet = false
            hadModal = true
        }
        if showEasterEgg { showEasterEgg = false; hadModal = true }
        if conversationToMoveProject != nil { conversationToMoveProject = nil; hadModal = true }
        if showArchivedProjectsSheet { showArchivedProjectsSheet = false; hadModal = true }
        showRenameAlert = false
        showDeleteConfirm = false
        showPinConfirm = false
        showPairingConfirm = false
        pendingPairing = nil

        NotificationCenter.default.post(name: .dismissAllPresentedModals, object: nil)
        if !excludingQuota || !showAccountQuota {
            if let existingPresented = Self.activePresentedViewController() {
                hadModal = true
                Self.dismissRemainingPresentedViewControllerIfNeeded(matching: existingPresented)
            }
        }
        return hadModal
    }

    private func handleNotificationRoute(_ route: PushNotificationManager.NotificationRoute) {
        PushNotificationManager.shared.clearPendingRouteIfMatching(route)
        switch route {
        case .cascade(let targetId, _):
            openConversationById(targetId)
        case .quota(_):
            openAccountQuotaSheet()
        case .deepLink(let url):
            handleDeepLink(url)
        }
    }

    private func openAccountQuotaSheet() {
        guard settings.isPaired else { return }
        PushNotificationManager.shared.clearPendingRouteIfMatching(.quota())
        if !usesSplitLayout && navigationPath.isEmpty {
            _ = dismissAllModals(excludingQuota: false)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                selectedMainTab = .cockpit
            }
            Task {
                await viewModel.fetchQuotas(force: true)
                await viewModel.fetchTokenHistory(force: false)
            }
            return
        }
        if showAccountQuota {
            Task {
                await viewModel.fetchQuotas(force: true)
            }
            return
        }
        let hadOtherModal = dismissAllModals(excludingQuota: true)
        if hadOtherModal {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
                guard settings.isPaired else { return }
                showAccountQuota = true
            }
        } else {
            showAccountQuota = true
        }
        Task {
            await viewModel.fetchQuotas(force: true)
        }
    }

    private func openConversation(_ item: ConversationItem) {
        if usesSplitLayout {
            navigationPath = [item]
        } else {
            navigationPath.append(item)
        }
    }

    private func openConversationById(_ targetId: String) {
        let trimmedId = targetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty, settings.isPaired else { return }
        PushNotificationManager.shared.clearPendingRouteIfMatching(.cascade(cascadeId: trimmedId))
        dismissAllModals()

        if usesDesktopWorkbench {
            desktopWorkbenchTargetCascadeID = trimmedId
            return
        }

        if navigationPath.last?.id == trimmedId {
            return
        }

        let targetItem: ConversationItem
        if let found = viewModel.conversations.first(where: { $0.id == trimmedId }) {
            targetItem = found
        } else if let draft = CacheManager.shared.getLocalDraftSession(id: trimmedId)?.toConversationItem() {
            targetItem = draft
        } else if let cached = CacheManager.shared.loadConversations().first(where: { $0.id == trimmedId }) {
            targetItem = cached
        } else {
            let taskMeta = viewModel.globalBackgroundTasks.first(where: { $0.conversationId == trimmedId })
            targetItem = ConversationItem(
                id: trimmedId,
                title: taskMeta?.conversationTitle ?? String(localized: "会话详情"),
                status: .running,
                stepCount: 1,
                workspaceName: taskMeta?.workspaceName ?? "",
                lastModified: Date()
            )
        }
        navigationPath = [targetItem]
    }
    
    private func toggleWorkspaceFilter(for item: ConversationItem) {
        let target: ConversationListViewModel.WorkspaceFilter = item.isPureChat ? .chat : .workspace(item.workspaceName)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            if viewModel.selectedWorkspaceFilter == target {
                viewModel.selectedWorkspaceFilter = nil
            } else {
                viewModel.selectedWorkspaceFilter = target
            }
        }
    }

    private func selectWorkspaceFilter(_ filter: ConversationListViewModel.WorkspaceFilter) {
        guard viewModel.selectedWorkspaceFilter != filter else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            viewModel.selectedWorkspaceFilter = filter
        }
    }

    private func clearWorkspaceFilter() {
        guard viewModel.selectedWorkspaceFilter != nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            viewModel.selectedWorkspaceFilter = nil
        }
    }

    private func handleNewConversationTapped() {
        guard let filter = viewModel.selectedWorkspaceFilter else {
            showNewConversation = true
            return
        }
        switch filter {
        case .chat:
            let session = CacheManager.shared.createLocalDraftSession(project: .pureChat)
            openConversation(session.toConversationItem())
        case .workspace(let wsName):
            let cachedProjects = ProjectCacheManager.shared.loadProjects()
            if let matched = cachedProjects.first(where: { !$0.isPureChat && ($0.name == wsName || $0.displayName == wsName) }) {
                let session = CacheManager.shared.createLocalDraftSession(project: matched)
                openConversation(session.toConversationItem())
            } else if let draftProj = viewModel.workspaceFilteredConversations.compactMap(\.draftProject).first(where: { !$0.isPureChat }) {
                let session = CacheManager.shared.createLocalDraftSession(project: draftProj)
                openConversation(session.toConversationItem())
            } else {
                showNewConversation = true
            }
        case .starred, .archived:
            showNewConversation = true
        }
    }

    private func workspaceFilterCapsule(for filter: ConversationListViewModel.WorkspaceFilter) -> some View {
        let totalCount = viewModel.workspaceTotalCount
        let options = viewModel.availableWorkspaceFilters
        return HStack(spacing: 8) {
            Menu {
                Button {
                    clearWorkspaceFilter()
                } label: {
                    Label(String(localized: "全部会话 (\(viewModel.totalVisibleCount))"), systemImage: "tray.full")
                }

                if !options.isEmpty {
                    Divider()
                    ForEach(options) { opt in
                        Button {
                            selectWorkspaceFilter(opt.filter)
                        } label: {
                            HStack {
                                Label(
                                    "\(opt.filter.displayName) (\(opt.count))",
                                    systemImage: opt.filter.isPureChat ? "bubble.left" : "folder"
                                )
                                if opt.filter == filter {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    AGLinearIcon(
                        filter.isPureChat ? .chat : .folder,
                        size: 12.5,
                        color: AGPalette.accentText(colorScheme),
                        lineWidth: 2.0
                    )
                    Text(filter.displayName)
                        .font(.system(size: 12.5, weight: .semibold, design: filter.isPureChat ? .default : .monospaced))
                        .foregroundColor(AGPalette.textPrimary(colorScheme))
                        .lineLimit(1)
                    AGLinearIcon(.chevronDown, size: 9.5, color: AGPalette.textSecondary(colorScheme), lineWidth: 2.1)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            Spacer(minLength: 4)

            Text(String(localized: "\(totalCount) 个会话"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(AGPalette.textSecondary(colorScheme))
                .contentTransition(.numericText())

            Button {
                clearWorkspaceFilter()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundColor(AGPalette.textTertiary(colorScheme))
                    .padding(.leading, 2)
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "退出项目筛选"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AGPalette.accentSoft(colorScheme))
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(AGPalette.accentFill(colorScheme).opacity(0.32), lineWidth: 1)
        )
    }

    // MARK: - v4.0 4-Tab Root Chrome (iPhone & iPad)

    private var actionRequiredCount: Int {
        viewModel.conversations.filter(\.status.needsAction).count
    }

    private var unreadSessionCount: Int {
        viewModel.visibleConversations.filter(\.isUnread).count
    }

    private var runningHubCount: Int {
        viewModel.globalBackgroundTasks.count + viewModel.visibleConversations.filter(\.isWorking).count
    }

    private var primaryQuotaPercent: Double? {
        viewModel.quotaResponse?.currentAccount?
            .resolvedQuotaDisplay(preferred: settings.selectedQuotaBucket)?
            .bucket.remainingPercent
    }

    private func startSessionWithPrompt(_ prompt: String) {
        let session = CacheManager.shared.createLocalDraftSession(project: .pureChat)
        CacheManager.shared.saveDraft(key: session.id, text: prompt)
        selectedMainTab = .sessions
        openConversation(session.toConversationItem())
    }

    @ViewBuilder
    private var activeNonSessionTabView: some View {
        switch selectedMainTab {
        case .sessions:
            EmptyView()
        case .hub:
            CommandHubTabView(
                conversations: viewModel.visibleConversations,
                globalBackgroundTasks: viewModel.globalBackgroundTasks,
                onTasksChanged: { updated in
                    viewModel.updateGlobalBackgroundTasks(updated)
                },
                onOpenConversationId: { cid in
                    openConversationById(cid)
                },
                onFilterWorkspaceInSessions: { wsName in
                    selectWorkspaceFilter(.workspace(wsName))
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        selectedMainTab = .sessions
                    }
                },
                onCreateSessionForProject: { project in
                    let session = CacheManager.shared.createLocalDraftSession(project: project)
                    selectedMainTab = .sessions
                    openConversation(session.toConversationItem())
                },
                onStartTemplateSession: { prompt in
                    startSessionWithPrompt(prompt)
                }
            )
        case .cockpit:
            CockpitDashboardView(
                quotaResponse: $viewModel.quotaResponse,
                tokenHistory: viewModel.tokenHistory,
                isLoadingTokenHistory: viewModel.isLoadingTokenHistory,
                onLoadTokenHistory: { force in
                    await viewModel.fetchTokenHistory(force: force)
                },
                onSwitch: { id in
                    try await viewModel.switchCockpitAccount(id: id)
                },
                onClaimBankedReset: { resetId, requestId in
                    _ = try await viewModel.claimBankedQuotaReset(resetId: resetId, requestId: requestId)
                },
                onRefresh: {
                    try await viewModel.refreshCockpitQuotas()
                },
                onAppearFetch: {
                    await viewModel.fetchQuotas(force: true)
                },
                enableSwitchButton: true,
                linkMonitor: viewModel.linkMonitor
            )
        case .system:
            SystemConnectionTabView(
                linkMonitor: viewModel.linkMonitor,
                onScanQRPair: { showQRScanner = true },
                onManualPair: { showManualInput = true },
                onOpenConversationId: { cid in
                    openConversationById(cid)
                }
            )
        }
    }

    private var iPhoneSessionsHeaderAndFilters: some View {
        VStack(spacing: 10) {
            // Top Brand & New Session Row
            HStack(spacing: 10) {
                Button(action: handleEasterEggTap) {
                    HStack(spacing: 8) {
                        MultigravityPrismSquircle(size: 28)
                        Text("会话")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundColor(AGPalette.textPrimary(colorScheme))
                        if viewModel.totalVisibleCount > 0 {
                            Text("\(viewModel.totalVisibleCount)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(AGPalette.textSecondary(colorScheme))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AGPalette.recessedWell(colorScheme)))
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: handleNewConversationTapped) {
                    HStack(spacing: 4) {
                        AGLinearIcon(.plus, size: 12.5, color: .white, lineWidth: 2.2)
                        Text("新会话")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(AGPalette.accentFill(colorScheme)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n", modifiers: .command)
            }

            // Embedded FTS5 Search Input
            HStack(spacing: 8) {
                AGLinearIcon(.search, size: 14.5, color: AGPalette.textTertiary(colorScheme), lineWidth: 1.95)
                TextField(
                    viewModel.selectedWorkspaceFilter.map { String(localized: "在「\($0.displayName)」全文检索...") }
                        ?? String(localized: "全文检索会话标题、代码或工作区..."),
                    text: $viewModel.searchQuery
                )
                .font(.system(size: 13.5))
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .autocorrectionDisabled()

                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(AGPalette.textTertiary(colorScheme))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AGPalette.cardBackground(colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AGPalette.border(colorScheme), lineWidth: 1)
            )

            // Horizontal Workspace Filter Chips
            let wsOptions = viewModel.availableWorkspaceFilters
            if !wsOptions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        workspaceChipPill(
                            title: String(localized: "全部 (\(viewModel.totalVisibleCount))"),
                            isSelected: viewModel.selectedWorkspaceFilter == nil,
                            action: clearWorkspaceFilter
                        )

                        ForEach(wsOptions) { opt in
                            workspaceChipPill(
                                title: "\(opt.filter.displayName) (\(opt.count))",
                                isSelected: viewModel.selectedWorkspaceFilter == opt.filter,
                                action: {
                                    if viewModel.selectedWorkspaceFilter == opt.filter {
                                        clearWorkspaceFilter()
                                    } else {
                                        selectWorkspaceFilter(opt.filter)
                                    }
                                }
                            )
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func workspaceChipPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                .foregroundColor(isSelected ? .white : AGPalette.textSecondary(colorScheme))
                .padding(.horizontal, 10.5)
                .padding(.vertical, 5.5)
                .background(
                    Capsule()
                        .fill(isSelected ? AGPalette.accentFill(colorScheme) : AGPalette.cardBackground(colorScheme))
                )
                .overlay(
                    Capsule()
                        .stroke(isSelected ? Color.clear : AGPalette.border(colorScheme), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var iPhoneTabbedRootView: some View {
        VStack(spacing: 0) {
            if GatewayCompatStore.shared.compat.isIncompatible {
                compatBanner(GatewayCompatStore.shared.compat.bannerText)
            }

            if selectedMainTab == .sessions {
                iPhoneSessionsHeaderAndFilters
                pairedContentView
            } else {
                activeNonSessionTabView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AGPageBackgroundView())
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AGBottomTabBar(
                selectedTab: $selectedMainTab,
                actionRequiredCount: actionRequiredCount,
                unreadSessionCount: unreadSessionCount,
                runningHubCount: runningHubCount,
                primaryQuotaPercent: primaryQuotaPercent,
                linkMonitor: viewModel.linkMonitor
            )
        }
        .onChange(of: viewModel.searchQuery) { _, _ in
            viewModel.scheduleContentSearch()
        }
        .onChange(of: viewModel.selectedWorkspaceFilter) { _, _ in
            if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                viewModel.scheduleContentSearch()
            }
        }
    }

    /// iPad sidebar: compact 4-segment switcher + active tab content.
    private var listWithChrome: some View {
        VStack(spacing: 0) {
            if GatewayCompatStore.shared.compat.isIncompatible {
                compatBanner(GatewayCompatStore.shared.compat.bannerText)
            }

            AGCompactSidebarTabBar(
                selectedTab: $selectedMainTab,
                actionRequiredCount: actionRequiredCount,
                runningHubCount: runningHubCount
            )
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 6)

            if selectedMainTab == .sessions {
                pairedContentView
                    .modifier(ConversationSearch(
                        text: $viewModel.searchQuery,
                        usesBottomCapsule: usesSplitLayout,
                        filterName: viewModel.selectedWorkspaceFilter?.displayName
                    ))
            } else {
                activeNonSessionTabView
            }
        }
        .background(AGPageBackgroundView())
        .navigationTitle("Multigravity")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: viewModel.searchQuery) { _, _ in
            viewModel.scheduleContentSearch()
        }
        .onChange(of: viewModel.selectedWorkspaceFilter) { _, _ in
            if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                viewModel.scheduleContentSearch()
            }
        }
        .toolbar {
            if usesSplitLayout && !settings.isDemoMode {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        settings.tabletDesktopWorkbenchEnabled = true
                    } label: {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(AGPalette.accentText(colorScheme))
                    }
                    .help(String(localized: "切换至桌面工作台"))
                }
            }
            if selectedMainTab == .sessions {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: handleNewConversationTapped) {
                        AGLinearIcon(.plus, size: 17, color: AGPalette.accentText(colorScheme), lineWidth: 2.1)
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .help(viewModel.selectedWorkspaceFilter.map { String(localized: "在 \($0.displayName) 新建会话") } ?? String(localized: "新建会话"))
                }
            }
        }
        .background(NavigationBarTapHelper(onTap: handleEasterEggTap))
    }
    
    /// iPad: the conversation list column is exactly the iPhone list (large title, native toolbar,
    /// search); the chat sits beside it. The sidebar toggle lives in the chat column's top-left, right
    /// of the list's "+" button, and stays in the same place when the list is collapsed.
    private var splitLayout: some View {
        HStack(spacing: 0) {
            if showSidebar {
                NavigationStack { listWithChrome }
                    .frame(width: 390)
                    .transition(.move(edge: .leading))
                Divider().ignoresSafeArea()
            }
            NavigationStack {
                Group {
                    if let item = navigationPath.last {
                        chatDestination(for: item)
                            .id(item.id)
                    } else {
                        ContentUnavailableView {
                            Label("选择一个会话", systemImage: "bubble.left.and.text.bubble.right")
                        } description: {
                            Text("从左侧选择会话查看，或新建一个会话")
                        } actions: {
                            Button("新建会话") { showNewConversation = true }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .toolbar {
                    SidebarToggleToolbarItem(isShown: showSidebar) {
                        withAnimation(.easeInOut(duration: 0.25)) { showSidebar.toggle() }
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    private func chatDestination(for item: ConversationItem) -> some View {
        ChatView(
            conversation: item,
            isNewConversation: item.isDraft || item.stepCount == 0,
            linkMonitor: viewModel.linkMonitor
        )
            .id(item.id)
            .environment(\.isSplitDetail, usesSplitLayout)
            .onAppear {
                guard !item.isDraft else { return }
                if let url = AppSettings.shared.gatewayURL {
                    APIClient.shared.notifySessionFocus(cascadeId: item.id, baseURL: url)
                }
                Task {
                    if let url = AppSettings.shared.gatewayURL {
                        await APIClient.shared.markConversationAsRead(
                            cascadeId: item.id,
                            lastModified: item.lastModified,
                            baseURL: url
                        )
                    } else {
                        CacheManager.shared.markConversationAsRead(cascadeId: item.id)
                    }
                }
            }
            .onDisappear {
                draftsVersion += 1
                viewModel.reloadFromCache()
            }
    }
    
    @ViewBuilder
    private var pairedContentView: some View {
        if isPairingInProgress || (viewModel.isLoading && viewModel.conversations.isEmpty) {
            refreshingSkeletonView
        } else if let err = viewModel.errorMessage, viewModel.conversations.isEmpty {
            errorView(err)
        } else if viewModel.selectedWorkspaceFilter == nil && viewModel.filteredConversations.isEmpty && unmatchedContentHits.isEmpty && !viewModel.isSearchingContent {
            emptyView
        } else {
            listView
        }
    }
    
    private var refreshingSkeletonView: some View {
        List {
            // Status bar showing refreshing indicator
            HStack(spacing: 10) {
                ProgressView()
                    .scaleEffect(0.9)
                Text(isPairingInProgress ? String(localized: "正在连接网关并同步会话列表...") : String(localized: "正在同步会话列表..."))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 4, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            
            // Skeleton placeholder cards
            ForEach(0..<4, id: \.self) { idx in
                skeletonConversationCard(opacity: 1.0 - Double(idx) * 0.18)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
    }
    
    private func skeletonConversationCard(opacity: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.08 * opacity))
                    .frame(width: 140, height: 16)
                Spacer()
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06 * opacity))
                    .frame(width: 48, height: 16)
            }
            HStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.primary.opacity(0.06 * opacity))
                    .frame(width: 80, height: 12)
                Spacer()
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.primary.opacity(0.05 * opacity))
                    .frame(width: 100, height: 12)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground).opacity(opacity))
        .cornerRadius(14)
    }
    
    private func errorView(_ err: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundColor(.orange)
            Text("无法连接网关")
                .font(.system(size: 17, weight: .semibold))
            Text(err)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            
            VStack(spacing: 10) {
                if viewModel.syncWarningCanLaunchUpstream || viewModel.isLaunchingUpstreamFromSyncWarning {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        viewModel.launchUpstreamFromSyncWarning()
                    } label: {
                        HStack(spacing: 6) {
                            if viewModel.isLaunchingUpstreamFromSyncWarning {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            Text(viewModel.syncWarningLaunchStatusText ?? String(localized: "启动电脑端 Antigravity"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(viewModel.isLaunchingUpstreamFromSyncWarning)

                    if let launchErr = viewModel.syncWarningLaunchError, !launchErr.isEmpty {
                        Text(launchErr)
                            .font(.system(size: 12))
                            .foregroundColor(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }

                HStack(spacing: 12) {
                    Button("智能重测端点") {
                        Task {
                            await ConnectionManager.shared.probeEndpoints()
                            await viewModel.fetchConversations()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    
                    Button("重试") {
                        Task {
                            await viewModel.fetchConversations()
                        }
                    }
                    .buttonStyle(.bordered)
                }
                
                Button("打开连接与设置") {
                    if settings.isPaired {
                        selectedMainTab = .system
                    } else {
                        showSettings = true
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(AGPalette.accentText(colorScheme))
                .padding(.top, 4)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private var emptyView: some View {
        ContentUnavailableView {
            Label(
                viewModel.searchQuery.isEmpty ? String(localized: "暂无会话") : String(localized: "未找到匹配会话"),
                systemImage: viewModel.searchQuery.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass"
            )
        } description: {
            Text(viewModel.searchQuery.isEmpty
                 ? String(localized: "可点击右上角 + 开启新会话，或下拉刷新同步")
                 : String(localized: "请尝试其他关键词搜索"))
        } actions: {
            if viewModel.searchQuery.isEmpty {
                Button("刷新列表") {
                    Task {
                        await viewModel.fetchConversations()
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }
    
    private var listView: some View {
        List {
            // Remote on-demand Antigravity desktop launch banner when upstream is down
            if viewModel.syncWarningCanLaunchUpstream || viewModel.isLaunchingUpstreamFromSyncWarning {
                remoteLaunchUpstreamBanner
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            // Top Urgent Approval Triage Card (1-tap approve/reject without opening chat)
            if viewModel.conversations.contains(where: \.status.needsAction) {
                UrgentApprovalTriageCardView(
                    conversations: viewModel.conversations,
                    onOpenConversation: { conv in
                        openConversation(conv)
                    },
                    onDecisionCompleted: {
                        await viewModel.fetchConversations(isBackgroundPoll: true)
                    }
                )
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if usesSplitLayout,
               viewModel.quotaResponse?.currentAccount?.resolvedQuotaDisplay(preferred: AppSettings.shared.selectedQuotaBucket) != nil {
                QuotaStatusBarView(account: viewModel.quotaResponse?.currentAccount, linkMonitor: viewModel.linkMonitor) {
                    selectedMainTab = .cockpit
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if usesSplitLayout, let activeFilter = viewModel.selectedWorkspaceFilter {
                workspaceFilterCapsule(for: activeFilter)
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)).combined(with: .move(edge: .top)))
            }

            if let activeFilter = viewModel.selectedWorkspaceFilter,
               viewModel.filteredConversations.isEmpty && unmatchedContentHits.isEmpty && !viewModel.isSearchingContent {
                VStack(spacing: 10) {
                    Image(systemName: viewModel.searchQuery.isEmpty ? (activeFilter.isPureChat ? "bubble.left" : "folder") : "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary)
                    Text(viewModel.searchQuery.isEmpty
                         ? String(localized: "「\(activeFilter.displayName)」暂无会话")
                         : String(localized: "在「\(activeFilter.displayName)」中未找到匹配会话"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                    Button("查看全部会话") {
                        clearWorkspaceFilter()
                    }
                    .font(.system(size: 13.5, weight: .semibold))
                    .buttonStyle(.bordered)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            
            ForEach(viewModel.filteredConversations) { item in
                conversationCard(for: item)
                    .offset(x: item.id == viewModel.filteredConversations.first?.id ? firstCardPeekOffset : 0)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        openConversation(item)
                    }
                    .modifier(RowActions(
                        isSplit: usesSplitLayout,
                        item: item,
                        onTogglePin: item.isSideQuestion ? nil : {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.togglePin(item: item)
                        },
                        onRename: item.isDraft ? nil : {
                            conversationToRename = item
                            renameText = item.title
                            showRenameAlert = true
                        },
                        onMoveToProject: (!item.isDraft && !item.isSideQuestion) ? {
                            conversationToMoveProject = item
                        } : nil,
                        onToggleArchive: (!item.isDraft && !item.isSideQuestion) ? {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.toggleArchive(item: item)
                        } : nil,
                        onToggleUnread: (!item.isDraft && !item.isArchived && !item.status.needsAction && !item.status.isError && !item.isWorking) ? {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task { await viewModel.setConversationUnread(for: item, unread: !item.isUnread) }
                        } : nil,
                        onDelete: {
                            conversationToDelete = item
                            showDeleteConfirm = true
                        }
                    ))
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button {
                            UserDefaults.standard.set(true, forKey: "has_seen_swipe_gesture_hint")
                            conversationToPin = item
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                showPinConfirm = true
                            }
                        } label: {
                            Image(uiImage: Self.pinActionImage(isPinned: item.isPinned))
                        }
                        .tint(.clear)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            UserDefaults.standard.set(true, forKey: "has_seen_swipe_gesture_hint")
                            conversationToDelete = item
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                showDeleteConfirm = true
                            }
                        } label: {
                            Image(uiImage: Self.trashActionImage)
                        }
                        .tint(.clear)
                    }

                    .confirmationDialog(
                        (conversationToPin?.isPinned == true)
                            ? String(localized: "确定取消置顶此会话吗？")
                            : String(localized: "确定置顶此会话吗？\n置顶后该会话将固定显示在会话列表顶部。"),
                        isPresented: Binding(
                            get: { showPinConfirm && conversationToPin?.id == item.id },
                            set: { if !$0 {
                                showPinConfirm = false
                                conversationToPin = nil
                            } }
                        ),
                        titleVisibility: .visible
                    ) {
                        Button((conversationToPin?.isPinned == true) ? String(localized: "取消置顶") : String(localized: "置顶会话")) {
                            showPinConfirm = false
                            if let target = conversationToPin {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                viewModel.togglePin(item: target)
                            }
                            conversationToPin = nil
                        }
                        Button("取消", role: .cancel) {
                            showPinConfirm = false
                            conversationToPin = nil
                        }
                    }

                    .confirmationDialog(
                        (conversationToDelete?.isDraft == true)
                            ? String(localized: "确定删除此草稿会话吗？\n此操作将删除本地临时会话且无法撤销。")
                            : String(localized: "确定删除此会话吗？\n此操作将永久删除会话记录且无法撤销。"),
                        isPresented: Binding(
                            get: { showDeleteConfirm && conversationToDelete?.id == item.id },
                            set: { if !$0 { 
                                showDeleteConfirm = false 
                                conversationToDelete = nil
                            } }
                        ),
                        titleVisibility: .visible
                    ) {
                        Button("删除", role: .destructive) {
                            showDeleteConfirm = false
                            let target = conversationToDelete ?? item
                            conversationToDelete = nil
                            if navigationPath.last?.id == target.id { navigationPath = [] }
                            Task {
                                await viewModel.deleteConversation(item: target)
                            }
                        }
                        Button("取消", role: .cancel) {
                            showDeleteConfirm = false
                            conversationToDelete = nil
                        }
                    }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.72), value: viewModel.filteredConversations.map(\.id))

            // 对话内容命中（language_server 全文搜索），与上面的标题/工作区匹配并列
            if !viewModel.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty,
               !unmatchedContentHits.isEmpty || viewModel.isSearchingContent {
                Section {
                    ForEach(unmatchedContentHits) { hit in
                        contentHitRow(hit)
                            .contentShape(Rectangle())
                            .onTapGesture { openConversation(hit.item) }
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text("对话内容匹配")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                        if viewModel.isSearchingContent {
                            ProgressView().scaleEffect(0.6)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(.spring(response: 0.42, dampingFraction: 0.72), value: viewModel.globalBackgroundTasks.isEmpty)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: viewModel.selectedWorkspaceFilter)
        .refreshable {
            await viewModel.pullToRefresh()
        }
    }

    private var remoteLaunchUpstreamBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(AGPalette.accentText(colorScheme))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(AGPalette.accentSoft(colorScheme)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.isLaunchingUpstreamFromSyncWarning
                         ? (viewModel.syncWarningLaunchStatusText ?? String(localized: "正在启动电脑端 Antigravity..."))
                         : String(localized: "电脑端 Antigravity 尚未运行"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(AGPalette.textPrimary(colorScheme))
                    Text(viewModel.syncWarningLaunchError ?? String(localized: "当前显示本地缓存，点击可远程唤醒电脑端服务"))
                        .font(.system(size: 11.5))
                        .foregroundColor(viewModel.syncWarningLaunchError != nil ? .orange : AGPalette.textSecondary(colorScheme))
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.launchUpstreamFromSyncWarning()
                } label: {
                    HStack(spacing: 4) {
                        if viewModel.isLaunchingUpstreamFromSyncWarning {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        Text(viewModel.isLaunchingUpstreamFromSyncWarning ? String(localized: "启动中") : String(localized: "远程启动"))
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(AGPalette.accentFill(colorScheme)))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isLaunchingUpstreamFromSyncWarning)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .agCard(cornerRadius: 14)
    }

    /// 内容命中里去掉已经按标题/工作区出现在上面列表中的会话，同时遵守当前项目筛选。
    private var unmatchedContentHits: [ConversationListViewModel.ContentSearchHit] {
        let shown = Set(viewModel.filteredConversations.map(\.id))
        let activeFilter = viewModel.selectedWorkspaceFilter
        return viewModel.contentHits.filter { hit in
            !shown.contains(hit.item.id) && (activeFilter?.matches(hit.item) ?? true)
        }
    }

    private func contentHitRow(_ hit: ConversationListViewModel.ContentSearchHit) -> some View {
        var highlight = AttributeContainer()
        highlight.backgroundColor = AGPalette.amberFill(colorScheme).opacity(0.28)
        let snippet = SearchSnippetHighlighter.attributed(
            snippet: hit.result.snippet,
            ranges: hit.result.snippetMatchRanges,
            highlight: highlight
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text(hit.item.title.isEmpty ? String(localized: "未命名会话") : hit.item.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(AGPalette.textPrimary(colorScheme))
                .lineLimit(1)
            if !hit.result.snippet.isEmpty {
                Text(snippet)
                    .font(.system(size: 13))
                    .foregroundColor(AGPalette.textSecondary(colorScheme))
                    .lineLimit(3)
            }
            if !hit.item.workspaceName.isEmpty {
                Text(hit.item.workspaceName)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(AGPalette.textTertiary(colorScheme))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .agCard(cornerRadius: 14)
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        if newPhase == .active {
            handleShareExtensionHandoff()
            if AppSettings.shared.isPaired {
                BackgroundKeepAliveManager.shared.refreshKeepAliveState()
                viewModel.startAutoRefresh()
                Task {
                    await viewModel.resumeActive()
                    await ProjectCacheManager.shared.fetchAndCacheProjects()
                }
            }
        } else if newPhase == .inactive {
            if AppSettings.shared.isPaired && AppSettings.shared.enableLiveActivities {
                let nonDraft = viewModel.conversations.filter { !$0.isDraft && !$0.isSubagent }
                ActivityManager.shared.syncWithConversations(nonDraft)
            }
        } else if newPhase == .background {
            if BackgroundKeepAliveManager.shared.shouldKeepAlive {
                BackgroundKeepAliveManager.shared.refreshKeepAliveState()
                viewModel.startAutoRefresh()
            } else {
                viewModel.stopAutoRefresh()
            }
        }
    }
    
    private func handleAppDidBecomeActive() {
        ActivityManager.shared.reconcileActiveActivities()
        handleShareExtensionHandoff()
        if AppSettings.shared.isPaired {
            viewModel.startAutoRefresh()
            PushNotificationManager.shared.syncAllTokensIfPaired()
            Task {
                await viewModel.resumeActive()
                await ProjectCacheManager.shared.fetchAndCacheProjects()
            }
        }
        if let pendingRoute = PushNotificationManager.shared.consumePendingRoute() {
            handleNotificationRoute(pendingRoute)
        }
    }
    
    private func handleTokenRevoked() {
        isPairingInProgress = false
        settings.unpair()
        LocalAlertWatcher.shared.resetForUnpair()
        BackgroundKeepAliveManager.shared.refreshKeepAliveState()
        viewModel.stopAutoRefresh()
        viewModel.conversations.removeAll()
        viewModel.selectedWorkspaceFilter = nil
        viewModel.errorMessage = nil
        viewModel.isLoading = false
        navigationPath = []
        showSettings = false
        CacheManager.shared.clearCache()
        DocumentCacheManager.shared.clearCache()
    }
    
    private var pendingPairingConfirmText: String {
        guard let info = pendingPairing else {
            return String(localized: "请确认这是你自己的电脑网关，不要配对来历不明的链接。")
        }
        let scheme = info.ssl ? "HTTPS" : "HTTP"
        let gatewayName = info.gatewayDisplayName
        return String(localized: "目标 \(info.host):\(info.port)（\(scheme)）。请确认这是你自己的 \(gatewayName)，不要配对来历不明的链接。")
    }
    
    @MainActor
    private func startPairing(info: PairingInfo) {
        showQRScanner = false
        pendingPairing = nil
        viewModel.errorMessage = nil
        isPairingInProgress = true
        
        Task {
            do {
                _ = try await PairingService.shared.pair(with: info)
                settings.refreshPairedState()
                LocalAlertWatcher.shared.resetForUnpair()
                BackgroundKeepAliveManager.shared.refreshKeepAliveState()
                if settings.enablePushNotifications && !settings.isDemoMode {
                    _ = await PushNotificationManager.shared.requestAuthorizationAndRegister()
                }
                viewModel.startAutoRefresh()
                await viewModel.fetchConversations()
                await ProjectCacheManager.shared.fetchAndCacheProjects()
                isPairingInProgress = false
            } catch {
                isPairingInProgress = false
                settings.unpair()
                pairingErrorMessage = error.localizedDescription
            }
        }
    }
    
    @MainActor
    private func confirmPendingPairing() async {
        guard let info = pendingPairing else { return }
        startPairing(info: info)
    }
    
    /// Consumes completed batches staged by `ShareExtension` in the shared App Group container.
    private func handleShareExtensionHandoff(preferredBatchId: String? = nil) {
        guard settings.isPaired else {
            if shareInbox.hasPendingAppGroupBatch() {
                shareInbox.discardAppGroupInbox()
                pairingErrorMessage = String(localized: "请先完成配对，再分享内容到 Multigravity")
            } else if preferredBatchId != nil {
                pairingErrorMessage = String(localized: "请先完成配对，再分享内容到 Multigravity")
            }
            return
        }
        _ = shareInbox.receiveFromAppGroup(preferredBatchId: preferredBatchId)
    }

    /// A document handed over by another app ("用其他应用打开" / share sheet "open in").
    private func handleSharedFile(_ url: URL) {
        guard settings.isPaired else {
            try? FileManager.default.removeItem(at: url)
            pairingErrorMessage = String(localized: "请先完成配对，再分享文件到 Multigravity")
            return
        }
        // Copy synchronously during `.onOpenURL` while any open-in security grant is still active.
        let hadModal = dismissAllModals()
        shareInbox.receive([url], presentSheetImmediately: !hadModal)
        if hadModal && shareInbox.hasStagedContent {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if shareInbox.hasStagedContent {
                    shareInbox.showSheet = true
                }
            }
        }
    }
    
    private func handleDeepLink(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "antigravity" || scheme == "agy" || scheme == "multigravity" else { return }
        let normalizedHost = url.host?.lowercased()

        // Handle multigravity://share?batch=... handoff from ShareExtension
        if normalizedHost == ShareExtensionHandoff.deepLinkHost.lowercased() {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let batchId = comps?.queryItems?.first(where: { $0.name == "batch" })?.value
            _ = dismissAllModals()
            handleShareExtensionHandoff(preferredBatchId: batchId)
            return
        }
        
        // Handle agy://pair pairing deep link
        if normalizedHost == "pair" {
            switch PairingService.shared.parsePairingURI(url.absoluteString) {
            case .success(let info):
                pendingPairing = info
                showPairingConfirm = true
            case .failure(let err):
                pairingErrorMessage = err.localizedDescription
            }
            return
        }

        // Handle antigravity://quota deep link (from Lock Screen / Home Screen / CarPlay Quota Widget / Quota Alert)
        if url.host == "quota" {
            openAccountQuotaSheet()
            return
        }
        
        // Handle antigravity://conversations or antigravity://home deep link (from Agent Status Widget)
        if url.host == "conversations" || url.host == "home" {
            dismissAllModals()
            selectedMainTab = .sessions
            navigationPath = []
            return
        }

        // Handle recording action deep link (e.g. from Dynamic Island / Lock Screen Live Activity)
        if url.host == "recording" {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let action = components?.queryItems?.first(where: { $0.name == "action" })?.value ?? "stop"
            let rawCid = components?.queryItems?.first(where: { $0.name == "cascadeId" })?.value ?? ""
            let cascadeId = CacheManager.isValidCascadeId(rawCid) ? rawCid : ""
            let sendImmediately = (action == "send")
            
            _ = AudioRecorderManager.shared.finishRecordingFromLiveActivity(
                sendImmediately: sendImmediately,
                targetCascadeId: cascadeId
            )
            
            if !cascadeId.isEmpty {
                openConversationById(cascadeId)
            } else {
                dismissAllModals()
            }
            return
        }
        
        let cascadeId: String
        if url.host == "cascade" {
            cascadeId = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if let host = url.host, !host.isEmpty {
            cascadeId = host
        } else {
            cascadeId = url.lastPathComponent
        }
        
        guard CacheManager.isValidCascadeId(cascadeId) else { return }
        openConversationById(cascadeId)
    }
    
    private func conversationCard(for item: ConversationItem) -> some View {
        let _ = draftsVersion
        let hasDraft = item.isDraft || CacheManager.shared.hasDraft(for: item.id)
        let isRecording = audioRecorder.isRecording && audioRecorder.currentCascadeId == item.id
        let indent = CGFloat(min(item.nestingDepth, 3) * 14)
        let resolvedModelId: String = {
            if let raw = CacheManager.shared.loadMemoryCachedSession(for: item.id)?.cascadeConfigRaw, !raw.isEmpty {
                return ModelDefaultsLogic.resolveActive(
                    raw: raw,
                    current: settings.activeModel,
                    geminiDefault: settings.favoriteModel1,
                    claudeDefault: settings.favoriteModel2
                )
            }
            return settings.activeModel
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                if item.isPinned {
                    AGLinearIcon(.pin, size: 12, color: AGPalette.amberText(colorScheme), lineWidth: 2.0)
                }

                if item.nestingDepth > 0 || (item.parentConversationId != nil && !item.parentConversationId!.isEmpty) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(AGPalette.accentText(colorScheme))
                } else {
                    ModelProviderBrandIcon(modelId: resolvedModelId, size: 12.5)
                }

                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundColor(AGPalette.textPrimary(colorScheme))

                Spacer(minLength: 6)

                if item.status.needsAction {
                    AGBadge("待审批", tone: .amber)
                } else if item.status.isError {
                    AGBadge("异常", tone: .rose)
                } else if item.isWorking {
                    let isTerminal = item.hasRunningTasks
                    let label = isTerminal ? String(localized: "执行命令") : String(localized: "运行中")
                    AGBadge(label, tone: .emerald) {
                        if isTerminal {
                            TerminalRunningIndicator(size: 11, color: AGPalette.emeraldText(colorScheme))
                        } else {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(AGPalette.emeraldText(colorScheme))
                        }
                    }
                } else if isRecording {
                    AGBadge("录音中", tone: .rose) {
                        Circle()
                            .fill(AGPalette.roseFill(colorScheme))
                            .frame(width: 6, height: 6)
                    }
                } else if hasDraft {
                    AGBadge("草稿", tone: .amber)
                } else if item.isUnread {
                    Circle()
                        .fill(AGPalette.accentFill(colorScheme))
                        .frame(width: 7, height: 7)
                }
            }

            HStack {
                HStack(spacing: 5) {
                    Button {
                        toggleWorkspaceFilter(for: item)
                    } label: {
                        AGLinearIcon(
                            item.isPureChat ? .chat : .folder,
                            size: 12,
                            color: AGPalette.textTertiary(colorScheme),
                            lineWidth: 1.9
                        )
                        .padding(.vertical, 5)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, -5)
                    .padding(.horizontal, -4)
                    .accessibilityLabel(String(localized: "筛选 \(item.workspaceName) 的会话"))

                    Text(item.workspaceName)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(AGPalette.textSecondary(colorScheme))
                        .lineLimit(1)
                        .allowsHitTesting(false)

                    if let branch = item.currentBranch, !branch.isEmpty {
                        Text("· \(branch)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(AGPalette.textTertiary(colorScheme))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }

                    if let pr = item.pullRequest {
                        GitHubPRPillBadge(item: pr, compact: true)
                    }
                }

                Spacer(minLength: 6)

                let trailingMeta: String = {
                    if item.isDraft || (item.stepCount == 0 && hasDraft) {
                        return item.relativeTimeString.isEmpty ? String(localized: "草稿") : String(localized: "草稿 · \(item.relativeTimeString)")
                    }
                    return item.relativeTimeString.isEmpty ? String(localized: "\(item.stepCount) 步") : String(localized: "\(item.stepCount) 步 · \(item.relativeTimeString)")
                }()

                Text(trailingMeta)
                    .font(.system(size: 11.5))
                    .foregroundColor(AGPalette.textTertiary(colorScheme))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12.5)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AGPalette.cardBackground(colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    (usesSplitLayout && selectedConversationID == item.id)
                        ? AGPalette.accentFill(colorScheme)
                        : (item.status.needsAction ? AGPalette.amberFill(colorScheme).opacity(0.45) : AGPalette.border(colorScheme)),
                    lineWidth: (usesSplitLayout && selectedConversationID == item.id) ? 1.5 : 1.0
                )
        )
        .padding(.leading, indent)
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 14, style: .continuous))
        .hoverEffect(.highlight)
    }
    
    private static let trashActionImage: UIImage = {
        let size: CGFloat = 40
        let circleDiameter: CGFloat = 38
        
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        
        let img = renderer.image { ctx in
            // 1. Draw solid red circle centered with 1pt inset for anti-aliasing
            let circleOffset = (size - circleDiameter) / 2
            let circleRect = CGRect(x: circleOffset, y: circleOffset, width: circleDiameter, height: circleDiameter)
            UIColor.systemRed.setFill()
            ctx.cgContext.fillEllipse(in: circleRect)
            
            // 2. Draw white trash icon centered inside the circle
            let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            if let baseSymbol = UIImage(systemName: "trash", withConfiguration: config) {
                let symbol = baseSymbol.withTintColor(.white, renderingMode: .alwaysOriginal)
                let trashX = (size - symbol.size.width) / 2
                let trashY = (size - symbol.size.height) / 2
                symbol.draw(at: CGPoint(x: trashX, y: trashY))
            }
        }
        return img.withRenderingMode(.alwaysOriginal)
    }()

    private static func pinActionImage(isPinned: Bool) -> UIImage {
        let size: CGFloat = 40
        let circleDiameter: CGFloat = 38
        
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        
        let img = renderer.image { ctx in
            let circleOffset = (size - circleDiameter) / 2
            let circleRect = CGRect(x: circleOffset, y: circleOffset, width: circleDiameter, height: circleDiameter)
            if isPinned {
                UIColor.systemGray.setFill()
            } else {
                UIColor.systemOrange.setFill()
            }
            ctx.cgContext.fillEllipse(in: circleRect)
            
            let iconName = isPinned ? "pin.slash.fill" : "pin.fill"
            let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            if let baseSymbol = UIImage(systemName: iconName, withConfiguration: config) {
                let symbol = baseSymbol.withTintColor(.white, renderingMode: .alwaysOriginal)
                let iconX = (size - symbol.size.width) / 2
                let iconY = (size - symbol.size.height) / 2
                symbol.draw(at: CGPoint(x: iconX, y: iconY))
            }
        }
        return img.withRenderingMode(.alwaysOriginal)
    }
}

private enum SwipeActionAdjuster {
    static let activateOnce: Void = {
        // Center swipe action button in card's vacated area by shifting 16pt (compensating for 16pt card margin)
        if let dynamicCls = NSClassFromString("_UISwipeActionDynamicButtonView") {
            let orig = #selector(UIView.layoutSubviews)
            let swiz = #selector(UIView.agy_swipeDynamicButtonViewLayoutSubviews)
            if let m1 = class_getInstanceMethod(dynamicCls, orig),
               let m2 = class_getInstanceMethod(UIView.self, swiz) {
                method_exchangeImplementations(m1, m2)
            }
        } else if let actionBtnCls = NSClassFromString("UISwipeActionButton") {
            let orig = #selector(UIView.layoutSubviews)
            let swiz = #selector(UIView.agy_swipeActionButtonLayoutSubviews)
            if let m1 = class_getInstanceMethod(actionBtnCls, orig),
               let m2 = class_getInstanceMethod(UIView.self, swiz) {
                method_exchangeImplementations(m1, m2)
            }
        }
    }()
}

private extension UIView {
    private func agy_computeSwipeButtonOffset() -> CGFloat {
        // Find ancestor PullView
        var current: UIView? = self.superview
        while let v = current {
            // Layer 1: Check cellEdge property on pull view
            // UIRectEdge.left (2) -> leading (+16), UIRectEdge.right (8) -> trailing (-16)
            if v.responds(to: NSSelectorFromString("cellEdge")) {
                if let edge = v.value(forKey: "cellEdge") as? UInt {
                    if edge == 2 {
                        return 16
                    } else if edge == 8 {
                        return -16
                    }
                }
            }
            
            // Layer 2: Check pull view frame relative to its superview / cell
            let className = String(describing: type(of: v))
            if className.contains("PullView") {
                if let parent = v.superview {
                    let midX = v.frame.midX
                    let parentMidX = parent.bounds.midX
                    if parentMidX > 0 {
                        return midX < parentMidX ? 16 : -16
                    }
                }
            }
            
            current = v.superview
        }
        
        // Layer 3: Check window coordinate
        if let window = self.window {
            let midX = self.convert(self.bounds, to: window).midX
            let winMidX = window.bounds.midX
            if winMidX > 0 {
                return midX < winMidX ? 16 : -16
            }
        }
        
        return -16
    }

    @objc func agy_swipeDynamicButtonViewLayoutSubviews() {
        agy_swipeDynamicButtonViewLayoutSubviews()
        let targetTransform = CGAffineTransform(translationX: agy_computeSwipeButtonOffset(), y: 0)
        if self.transform != targetTransform {
            self.transform = targetTransform
        }
    }
    
    @objc func agy_swipeActionButtonLayoutSubviews() {
        agy_swipeActionButtonLayoutSubviews()
        let targetTransform = CGAffineTransform(translationX: agy_computeSwipeButtonOffset(), y: 0)
        if self.transform != targetTransform {
            self.transform = targetTransform
        }
    }
    
    var nearestNavigationController: UINavigationController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let nav = next as? UINavigationController {
                return nav
            }
            if let vc = next as? UIViewController, let nav = vc.navigationController {
                return nav
            }
            responder = next
        }
        return nil
    }
}

class NavigationBarTapGestureRecognizer: UITapGestureRecognizer {}

private final class NavigationBarHookView: UIView {
    weak var coordinator: NavigationBarTapHelper.Coordinator?
    
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            configure()
        }
    }
    
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview != nil {
            configure()
        }
    }
    
    func configure() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard let nav = self.nearestNavigationController else { return }
            let navBar = nav.navigationBar
            let recognizers = navBar.gestureRecognizers ?? []
            if !recognizers.contains(where: { $0 is NavigationBarTapGestureRecognizer }) {
                guard let coordinator = self.coordinator else { return }
                let tap = NavigationBarTapGestureRecognizer(target: coordinator, action: #selector(NavigationBarTapHelper.Coordinator.handleTap))
                tap.cancelsTouchesInView = false
                tap.delegate = coordinator
                navBar.addGestureRecognizer(tap)
            }
        }
    }
}

private struct NavigationBarTapHelper: UIViewRepresentable {
    let onTap: () -> Void
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }
    
    func makeUIView(context: Context) -> NavigationBarHookView {
        let view = NavigationBarHookView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        return view
    }
    
    func updateUIView(_ uiView: NavigationBarHookView, context: Context) {
        uiView.coordinator = context.coordinator
        uiView.configure()
    }
    
    class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            guard let navBar = gesture.view as? UINavigationBar else { return }
            let point = gesture.location(in: navBar)
            if isTouchOnTitle(point: point, in: navBar) {
                onTap()
            }
        }
        
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return true
        }
        
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let navBar = gestureRecognizer.view as? UINavigationBar else { return false }
            // Only active when the top item is the root Multigravity view
            if let topTitle = navBar.topItem?.title, !topTitle.contains("Multigravity") {
                return false
            }
            
            // Check if touch is on an interactive control (gear, plus, search, etc.)
            var current: UIView? = touch.view
            while let v = current, v !== navBar {
                if v is UIControl && !(v is UILabel) {
                    return false
                }
                let clsName = NSStringFromClass(type(of: v))
                if clsName.contains("ButtonBarButton") || clsName.contains("Search") {
                    return false
                }
                current = v.superview
            }
            
            let point = touch.location(in: navBar)
            return isTouchOnTitle(point: point, in: navBar)
        }
        
        private func isTouchOnTitle(point: CGPoint, in navBar: UINavigationBar) -> Bool {
            // 1. Search for any label containing "Multigravity"
            let labels = findTitleLabels(in: navBar)
            for label in labels where !label.isHidden && label.alpha > 0.05 {
                let frameInNavBar = label.convert(label.bounds, to: navBar)
                let hitRect = frameInNavBar.insetBy(dx: -20, dy: -12)
                if hitRect.contains(point) {
                    return true
                }
            }
            
            // 2. Fallback geometry heuristic
            let width = navBar.bounds.width
            let height = navBar.bounds.height
            if height > 54 {
                // Large title expanded: located in leading area below top bar (y: 36..height, x: 12..width * 0.75)
                let largeTitleRect = CGRect(x: 12, y: 36, width: min(260, width * 0.75), height: height - 36)
                if largeTitleRect.contains(point) {
                    return true
                }
            } else {
                // Inline title collapsed: centered in top bar (y: 0..44, x: center 50%)
                let inlineTitleRect = CGRect(x: width * 0.22, y: 0, width: width * 0.56, height: 44)
                if inlineTitleRect.contains(point) {
                    return true
                }
            }
            return false
        }
        
        private func findTitleLabels(in view: UIView) -> [UILabel] {
            var results: [UILabel] = []
            if let label = view as? UILabel, let text = label.text, text.contains("Multigravity") {
                results.append(label)
            }
            for subview in view.subviews {
                results.append(contentsOf: findTitleLabels(in: subview))
            }
            return results
        }
    }
}




/// Row interactions: native context menu on both iPhone and iPad with Pin, Rename, Move to Project, Archive, Read/Unread, and Delete.
private struct RowActions: ViewModifier {
    let isSplit: Bool
    let item: ConversationItem
    var onTogglePin: (() -> Void)? = nil
    var onRename: (() -> Void)? = nil
    var onMoveToProject: (() -> Void)? = nil
    var onToggleArchive: (() -> Void)? = nil
    var onToggleUnread: (() -> Void)? = nil
    let onDelete: () -> Void
    
    func body(content: Content) -> some View {
        content.contextMenu {
            if let onTogglePin {
                Button {
                    onTogglePin()
                } label: {
                    Label(
                        item.isPinned ? String(localized: "取消置顶") : String(localized: "置顶会话"),
                        systemImage: item.isPinned ? "pin.slash" : "pin"
                    )
                }
            }
            if !item.isDraft, let onRename {
                Button {
                    onRename()
                } label: {
                    Label(String(localized: "重命名"), systemImage: "pencil")
                }
            }
            if !item.isDraft && !item.isSideQuestion, let onMoveToProject {
                Button {
                    onMoveToProject()
                } label: {
                    Label(String(localized: "移至其他项目"), systemImage: "folder.badge.gearshape")
                }
            }
            if !item.isDraft && !item.isSideQuestion, let onToggleArchive {
                Button {
                    onToggleArchive()
                } label: {
                    Label(
                        item.isArchived ? String(localized: "取消归档") : String(localized: "归档会话"),
                        systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox"
                    )
                }
            }
            if let onToggleUnread {
                Button {
                    onToggleUnread()
                } label: {
                    Label(
                        item.isUnread ? String(localized: "标为已读") : String(localized: "标为未读"),
                        systemImage: item.isUnread ? "envelope.open" : "envelope.badge"
                    )
                }
            }
            Divider()
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label(String(localized: "删除"), systemImage: "trash")
            }
        }
    }
}

/// Sheet for moving a conversation to another project or detaching it to standalone chat.
private struct MoveConversationProjectPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let conversation: ConversationItem
    let onSelectProjectId: (String) -> Void

    @State private var projects: [ProjectItem] = ProjectCacheManager.shared.loadProjects()
    @State private var isLoading: Bool = false

    private var currentProjectId: String {
        (conversation.projectID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectableProjects: [ProjectItem] {
        projects.filter { project in
            let rid = (project.rawId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !rid.isEmpty && rid != "outside-of-project" && !project.archived
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !currentProjectId.isEmpty && currentProjectId != "outside-of-project" {
                    Section {
                        Button {
                            onSelectProjectId("outside-of-project")
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(localized: "移出项目"))
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Text(String(localized: "转为不关联项目的独立会话"))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section(String(localized: "目标项目")) {
                    if isLoading && selectableProjects.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(String(localized: "正在加载项目列表..."))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                    } else if selectableProjects.isEmpty {
                        Text(String(localized: "暂无可移入的项目"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(selectableProjects) { project in
                            let pid = (project.rawId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let isCurrent = !currentProjectId.isEmpty && currentProjectId == pid
                            Button {
                                guard !isCurrent else { dismiss(); return }
                                onSelectProjectId(pid)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: project.isCloud ? "cloud" : "folder")
                                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(project.displayName)
                                            .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if !project.path.isEmpty {
                                            Text(project.path)
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "移至项目"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消")) { dismiss() }
                }
            }
            .task {
                isLoading = true
                let fetched = await ProjectCacheManager.shared.fetchAndCacheProjects()
                if !fetched.isEmpty { projects = fetched }
                isLoading = false
            }
        }
    }
}

/// Sheet for inspecting & restoring archived projects.
private struct ArchivedProjectsManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: ConversationListViewModel

    var body: some View {
        NavigationStack {
            List {
                if viewModel.isLoadingArchivedProjects && viewModel.archivedProjects.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(String(localized: "正在加载已归档项目..."))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
                } else if viewModel.archivedProjects.isEmpty {
                    Text(String(localized: "暂无已归档项目"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    ForEach(viewModel.archivedProjects) { project in
                        let pid = (project.rawId ?? project.id).trimmingCharacters(in: .whitespacesAndNewlines)
                        HStack(spacing: 12) {
                            Image(systemName: "archivebox")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.displayName)
                                    .font(.system(size: 15, weight: .medium))
                                if !project.path.isEmpty {
                                    Text(project.path)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Spacer()
                            Button(String(localized: "恢复")) {
                                Task {
                                    _ = await viewModel.setProjectArchived(projectId: pid, archived: false)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "已归档项目"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "完成")) { dismiss() }
                }
            }
            .task {
                await viewModel.loadArchivedProjects()
            }
        }
    }
}


/// Show/hide button for the conversation list column, placed in the chat column's toolbar.
private struct SidebarToggleToolbarItem: ToolbarContent {
    let isShown: Bool
    let action: () -> Void
    
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: action) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 16, weight: .semibold))
            }
            .accessibilityLabel(isShown ? String(localized: "收起侧栏") : String(localized: "展开侧栏"))
        }
    }
}


/// iPhone: the system search field (a Liquid Glass capsule at the bottom). On iPad the system moves it into
/// the top toolbar, so the same bottom capsule is drawn by hand with the native glass effect.
private struct ConversationSearch: ViewModifier {
    @Binding var text: String
    let usesBottomCapsule: Bool
    var filterName: String? = nil

    private var prompt: String {
        if let filterName, !filterName.isEmpty {
            return String(localized: "在「\(filterName)」中搜索...")
        }
        return String(localized: "搜索会话或工作区...")
    }
    
    func body(content: Content) -> some View {
        if usesBottomCapsule {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(prompt, text: $text)
                        .textFieldStyle(.plain)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        } else {
            content.searchable(text: $text, prompt: prompt)
        }
    }
}

/// 原样复刻电脑端 (status-task-running) 终端指令动效指示器
/// - 视口: 16x16
/// - 提示符 >: M3.7 5.2L6.7 8L3.7 10.8 (strokeWidth 1.4, round cap/join)
/// - 光标下划线 _: M8.3 10.8H12.3
/// - 动画: 1.05s 周期, 0~55% 显示, 56~100% 隐藏
struct TerminalRunningIndicator: View {
    var size: CGFloat = 12
    var color: Color = .green
    
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            let elapsed = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.05)
            let isCaretVisible = elapsed <= 0.5775 // 55% of 1.05s
            
            Canvas { context, canvasSize in
                let scale = canvasSize.width / 16.0
                let stroke = StrokeStyle(lineWidth: 1.4 * scale, lineCap: .round, lineJoin: .round)
                
                // 1. 终端提示符 >
                var prompt = Path()
                prompt.move(to: CGPoint(x: 3.7 * scale, y: 5.2 * scale))
                prompt.addLine(to: CGPoint(x: 6.7 * scale, y: 8.0 * scale))
                prompt.addLine(to: CGPoint(x: 3.7 * scale, y: 10.8 * scale))
                context.stroke(prompt, with: .color(color), style: stroke)
                
                // 2. 下划线光标 _
                if isCaretVisible {
                    var caret = Path()
                    caret.move(to: CGPoint(x: 8.3 * scale, y: 10.8 * scale))
                    caret.addLine(to: CGPoint(x: 12.3 * scale, y: 10.8 * scale))
                    context.stroke(caret, with: .color(color), style: stroke)
                }
            }
            .frame(width: size, height: size)
        }
    }
}
