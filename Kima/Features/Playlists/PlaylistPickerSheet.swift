import SwiftUI

// MARK: - PlaylistPickerSheet

/// Add-to-Playlist sheet, presented app-wide from `AppShellView` off `env.playlistPicker.source`.
/// It renders the picker model's state and forwards taps; the model owns the flow.
struct PlaylistPickerSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(ToastCenter.self) private var toast

    /// Create-new-playlist alert state.
    @State private var showCreateAlert = false
    @State private var newName = ""

    private var model: PlaylistPickerModel { env.playlistPicker }

    var body: some View {
        NavigationStack {
            ZStack {
                KimaScreenGround()
                content
                // Topmost layer so success/error toasts render above the sheet (the app-level
                // overlay sits behind the presented sheet). Same ToastCenter, so it stays in sync.
                KimaToastOverlay()
            }
            .navigationTitle("add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("close") { model.dismiss() }
                        .foregroundStyle(KimaColor.textSecondary)
                }
            }
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(KimaColor.base)
        .task { await model.load() }
        .alert("new playlist", isPresented: $showCreateAlert) {
            TextField("playlist name", text: $newName)
                .autocorrectionDisabled()
            Button("create") {
                let name = newName
                newName = ""
                Task { await model.createAndAdd(named: name, toast: toast) }
            }
            Button("cancel", role: .cancel) { newName = "" }
        } message: {
            Text("create a playlist and add \(model.countLabel) to it.")
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            selectionStatus
            newPlaylistButton
                .padding(.horizontal, KimaSpacing.lg)
                .padding(.top, KimaSpacing.sm)
                .padding(.bottom, KimaSpacing.md)

            KimaHairline().padding(.horizontal, KimaSpacing.lg)

            if model.isLoadingPlaylists {
                KimaLoadingState { Task { await model.reloadPlaylists() } }
            } else if model.loadFailed {
                KimaErrorState(message: "couldn't load playlists") { Task { await model.reloadPlaylists() } }
            } else if model.playlists.isEmpty {
                messageState(
                    icon: "music.note.list",
                    title: "no playlists yet",
                    subtitle: "create one to get started."
                )
            } else {
                playlistList
            }
        }
    }

    private var selectionStatus: some View {
        Text(model.statusLabel)
            .font(KimaType.meta)
            .foregroundStyle(KimaColor.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, KimaSpacing.lg)
            .padding(.top, KimaSpacing.md)
    }

    private var newPlaylistButton: some View {
        KimaPrimaryButton(title: "new playlist", systemImage: "plus", size: .compact) {
            showCreateAlert = true
        }
        .disabled(model.isBusy)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playlistList: some View {
        ScrollView {
            LazyVStack(spacing: KimaSpacing.xs) {
                ForEach(model.playlists) { playlist in
                    PlaylistPickerRow(playlist: playlist) {
                        Task { await model.add(to: playlist, toast: toast) }
                    }
                    .background(KimaColor.surface, in: RoundedRectangle(cornerRadius: KimaRadius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: KimaRadius.card, style: .continuous)
                            .strokeBorder(KimaColor.hairline, lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, KimaSpacing.lg)
            .padding(.top, KimaSpacing.md)
            .padding(.bottom, KimaSpacing.xl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .kimaKeyboardSafeCanvas()
        .disabled(model.isBusy)
        .opacity(model.isBusy ? 0.45 : 1)
        .overlay { if model.isAdding { addingOverlay } }
    }

    // MARK: - States

    private var addingOverlay: some View {
        ZStack {
            KimaColor.base.opacity(0.35).ignoresSafeArea()
            ProgressView().tint(KimaColor.brand)
        }
    }

    private func messageState(icon: String, title: String, subtitle: String) -> some View {
        KimaEmptyState(icon: icon, title: title, message: subtitle)
    }
}
