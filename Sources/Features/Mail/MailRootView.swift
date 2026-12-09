import SwiftUI

struct MailRootView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState

    let account: MailAccount

    @State private var isSidebarOpen = false
    @State private var dragOffset: CGFloat = 0
    @State private var showComposeSheet = false
    @State private var showSettingsSheet = false
    @State private var selectedEmailId: String?
    @State private var isEditMode = false
    @State private var selectedIds: Set<String> = []
    @State private var contextComposeMode: ComposeMode?

    private let sidebarWidth: CGFloat = 290

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationStack {
                EmailListView(
                    selectedEmailId: $selectedEmailId,
                    isEditMode: $isEditMode,
                    selectedIds: $selectedIds,
                    onContextCompose: { mode in
                        contextComposeMode = mode
                    }
                )
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            Haptics.light()
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                isSidebarOpen.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sidebar.left")
                                if appState.isSSEConnected {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 6, height: 6)
                                }
                            }
                        }
                        .accessibilityLabel("打开文件夹侧边栏")
                    }

                    ToolbarItem(placement: .principal) {
                        Menu {
                            ForEach(appState.mailboxes) { mailbox in
                                Button {
                                    Haptics.selection()
                                    Task { await appState.selectMailbox(mailbox) }
                                } label: {
                                    Label(
                                        mailbox.unreadEmails > 0
                                            ? "\(mailbox.displayName) (\(mailbox.unreadEmails))"
                                            : mailbox.displayName,
                                        systemImage: mailbox.systemImage
                                    )
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(appState.selectedMailbox?.displayName ?? "收件箱")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if !appState.emails.isEmpty {
                            Button {
                                Haptics.selection()
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isEditMode.toggle()
                                    if !isEditMode {
                                        selectedIds.removeAll()
                                    }
                                }
                            } label: {
                                Text(isEditMode ? "完成" : "选择")
                                    .font(.subheadline.weight(.medium))
                            }
                        }

                        if !isEditMode {
                            Button {
                                Haptics.light()
                                showComposeSheet = true
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .fontWeight(.semibold)
                            }
                            .accessibilityLabel("写新邮件")
                        }
                    }
                }
                .navigationDestination(item: $selectedEmailId) { emailId in
                    EmailDetailView(
                        emailId: emailId,
                        onNavigateToEmail: { nextId in
                            selectedEmailId = nextId
                        }
                    )
                }
            }
            .offset(x: currentContentOffset)
            .disabled(isSidebarOpen)
            .overlay {
                if isSidebarOpen || dragOffset > 0 {
                    Color.black
                        .opacity(backdropOpacity)
                        .ignoresSafeArea()
                        .offset(x: currentContentOffset)
                        .onTapGesture {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                                isSidebarOpen = false
                            }
                        }
                }
            }

            if isSidebarOpen || dragOffset > 0 {
                MailboxSidebarView(
                    account: account,
                    onSelectMailbox: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                            isSidebarOpen = false
                        }
                    },
                    onOpenSettings: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                            isSidebarOpen = false
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            showSettingsSheet = true
                        }
                    }
                )
                .frame(width: sidebarWidth)
                .ignoresSafeArea(edges: .bottom)
                .offset(x: currentSidebarOffset)
                .shadow(color: .black.opacity(0.35), radius: 18, x: 4)
                .transition(.move(edge: .leading))
            }

            if let undo = appState.activeUndo {
                VStack {
                    Spacer()
                    UndoToastView(banner: undo, duration: AppState.undoDuration) {
                        appState.cancelUndo()
                    }
                    // A new toast must restart its countdown bar instead of reusing the old view state.
                    .id(undo.id)
                    .padding(.bottom, isEditMode ? 70 : 18)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(50)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: appState.activeUndo?.id)
        .simultaneousGesture(edgeSwipeGesture)
        .task(id: account.id) {
            await appState.bootstrapIfNeeded(for: account)
            consumePendingDeepLink()
        }
        .onChange(of: authManager.pendingDeepLinkEmailId) { _, _ in
            consumePendingDeepLink()
        }
        .sheet(isPresented: $showComposeSheet) {
            ComposeView(mode: .new)
        }
        .sheet(item: $contextComposeMode) { mode in
            ComposeView(mode: mode)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView()
        }
    }

    private var currentContentOffset: CGFloat {
        let base = isSidebarOpen ? sidebarWidth : 0
        return max(0, min(sidebarWidth, base + dragOffset))
    }

    private var currentSidebarOffset: CGFloat {
        currentContentOffset - sidebarWidth
    }

    private var backdropOpacity: Double {
        Double(currentContentOffset / sidebarWidth) * 0.45
    }

    private var edgeSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard selectedEmailId == nil && !isEditMode else { return }
                let startedNearLeftEdge = value.startLocation.x < 28
                if !isSidebarOpen && startedNearLeftEdge && value.translation.width > 0 {
                    dragOffset = min(sidebarWidth, value.translation.width)
                } else if isSidebarOpen && value.translation.width < 0 {
                    dragOffset = max(-sidebarWidth, value.translation.width)
                }
            }
            .onEnded { value in
                guard selectedEmailId == nil && !isEditMode else {
                    dragOffset = 0
                    return
                }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    if !isSidebarOpen {
                        if dragOffset > sidebarWidth * 0.35 || value.predictedEndTranslation.width > sidebarWidth * 0.6 {
                            isSidebarOpen = true
                            Haptics.light()
                        }
                    } else {
                        if dragOffset < -sidebarWidth * 0.25 || value.predictedEndTranslation.width < -sidebarWidth * 0.5 {
                            isSidebarOpen = false
                        }
                    }
                    dragOffset = 0
                }
            }
    }

    private func consumePendingDeepLink() {
        if let id = authManager.pendingDeepLinkEmailId {
            selectedEmailId = id
            authManager.pendingDeepLinkEmailId = nil
        }
    }
}
