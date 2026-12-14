import SwiftUI
import Observation

// MARK: - ViewModel

/// The first-run screen's model: a `ScanJob` over the keychain-built client (this screen runs before
/// `AppEnvironment`, so it has no live scan events), and the words the screen shows for each of the job's states.
@MainActor
@Observable
final class SyncProgressViewModel {
    enum Phase: Equatable {
        case starting
        case scanning(progress: Double)
        case completed
        case failed(String)
        /// The server stopped answering: before the scan began (`scanStarted` false) or after.
        case lostTouch(scanStarted: Bool)
    }

    static let lostTouchTitle = "lost touch with the server"
    static let startRetryInterval: Duration = .seconds(10)

    let server: KimaServer
    private let job: ScanJob
    private var sessionExpired = false
    /// API-client seam: the signed-in client for `server`, nil when the session is gone. Tests hand in a stub.
    private let makeClient: (KimaServer) -> KimaAPIClient?
    /// The pause between the scan finishing and moving on, so "done" is seen.
    private let completionPause: Duration
    private let onComplete: () -> Void
    private var hasCompleted = false

    init(server: KimaServer,
         job: ScanJob? = nil,
         makeClient: @escaping (KimaServer) -> KimaAPIClient? = { server in
             KimaCredential.fromKeychain(for: server).map { KimaAPIClient(server: server, credential: $0) }
         },
         completionPause: Duration = .seconds(1),
         onComplete: @escaping () -> Void = {}) {
        self.server = server
        self.job = job ?? ScanJob(startRetryInterval: Self.startRetryInterval)
        self.makeClient = makeClient
        self.completionPause = completionPause
        self.onComplete = onComplete
    }

    var phase: Phase {
        if sessionExpired { return .failed("session expired — go back and sign in again.") }
        switch job.state {
        case .idle, .starting: return .starting
        case .running(let progress): return .scanning(progress: progress)
        case .completed: return .completed
        case .failed: return .failed("library scan failed. you can scan again from kima's web settings.")
        case .startFailed:
            return .failed("couldn't start the library scan. tap skip; you can scan later from kima's web settings.")
        case .waitingToStart: return .lostTouch(scanStarted: false)
        case .unreachable: return .lostTouch(scanStarted: true)
        }
    }

    func start() {
        guard let client = makeClient(server) else {
            sessionExpired = true
            return
        }
        sessionExpired = false
        job.start(client: client)
    }

    func stop() { job.cancel() }

    /// Hands control on, once: "skip" and the finished-scan pause both come here, and the second is ignored.
    func complete() {
        guard !hasCompleted else { return }
        hasCompleted = true
        onComplete()
    }

    /// Waits out the pause, then hands control on. A cancelled wait (the screen went away) hands nothing on.
    func completeAfterPause() async {
        try? await Task.sleep(for: completionPause)
        guard !Task.isCancelled else { return }
        complete()
    }

    // MARK: - Display helpers

    /// Progress to show: 0 while starting, server value clamped to 90 while scanning
    /// (avoids showing 100 before the server says "completed"), 100 when done.
    var displayProgress: Double {
        switch phase {
        case .starting:                  return 0
        case .scanning(let p):           return min(p, 90)
        case .completed:                 return 100
        case .failed, .lostTouch:        return 0
        }
    }

    /// The title over the progress: web's "lost touch with the server" while the job cannot reach it.
    var title: String {
        switch phase {
        case .completed: return "done"
        case .lostTouch: return Self.lostTouchTitle
        default: return "scanning your library"
        }
    }

    var statusMessage: String {
        switch phase {
        case .starting, .scanning:
            return "scanning your library…"
        case .completed:
            return "done"
        case .failed(let msg):
            return msg
        case .lostTouch(let scanStarted):
            return scanStarted
                ? "the server stopped answering, so the scan's outcome is not known. this page keeps checking."
                : "the server is not answering, so the scan has not started. this page keeps trying."
        }
    }

    var completedStepIds: Set<String> {
        switch phase {
        case .completed:
            return ["tracks", "library", "albums", "indexes"]
        case .scanning(let p):
            var ids = Set<String>()
            if p >= 15 { ids.insert("tracks") }
            if p >= 30 { ids.insert("library") }
            if p >= 50 { ids.insert("albums") }
            if p >= 70 { ids.insert("indexes") }
            return ids
        default:
            return []
        }
    }

    var isActive: Bool {
        switch phase {
        case .starting, .scanning: return true
        case .completed, .failed, .lostTouch: return false
        }
    }
}

// MARK: - View

/// Post-registration screen: starts the initial library scan, shows determinate progress,
/// and transitions into the app when the scan completes (or lets the user skip).
struct SyncProgressView: View {
    let host: String
    @State private var vm: SyncProgressViewModel

    init(server: KimaServer, host: String, onComplete: @escaping () -> Void) {
        self.host = host
        _vm = State(initialValue: SyncProgressViewModel(server: server, onComplete: onComplete))
    }

    private let steps: [(id: String, label: String)] = [
        ("tracks",  "scanning tracks"),
        ("library", "building library"),
        ("albums",  "organizing albums"),
        ("indexes", "creating indexes"),
    ]

    var body: some View {
        ZStack {
            AmbientFieldBackdrop(palette: nil).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: KimaSpacing.xl) {
                    header
                    progressBar
                    if case let .failed(msg) = vm.phase { KimaErrorCard(message: msg) }
                    stepsGrid
                    Spacer(minLength: KimaSpacing.huge)
                }
                .padding(.horizontal, KimaSpacing.lg)
                .padding(.top, KimaSpacing.xl)
                .kimaReadableWidth(alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) { footer }
        .navigationBarBackButtonHidden(true)
        .onAppear { vm.start() }
        .onDisappear { vm.stop() }
        .task(id: vm.phase == .completed) {
            guard vm.phase == .completed else { return }
            await vm.completeAfterPause()
        }
    }

    // MARK: - Subviews

    private var header: some View {
        VStack(alignment: .leading, spacing: KimaSpacing.sm) {
            Text(vm.title)
                .font(KimaType.pageTitle).foregroundStyle(KimaColor.textPrimary).tracking(-0.4)
            Text(vm.isActive
                 ? "scanning your library on \(host). this can take a few minutes."
                 : vm.statusMessage)
                .font(KimaType.body).foregroundStyle(KimaColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        if vm.isActive || vm.phase == .completed {
            VStack(alignment: .leading, spacing: KimaSpacing.sm) {
                KimaProgressBar(fraction: vm.displayProgress / 100, height: 4, track: KimaColor.surfaceRaised)
                    .animation(.easeOut(duration: 0.5), value: vm.displayProgress)
                Text(vm.isActive ? "\(Int(vm.displayProgress))% complete" : "complete")
                    .font(KimaType.caption).foregroundStyle(KimaColor.textMuted)
            }
        }
    }

    private var stepsGrid: some View {
        let done = vm.completedStepIds
        return LazyVGrid(
            columns: [GridItem(.flexible()), GridItem(.flexible())],
            spacing: KimaSpacing.md
        ) {
            ForEach(steps, id: \.id) { step in
                HStack(spacing: KimaSpacing.sm) {
                    stepBadge(complete: done.contains(step.id))
                    Text(step.label)
                        .font(KimaType.caption)
                        .foregroundStyle(done.contains(step.id) ? KimaColor.textPrimary : KimaColor.textMuted)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(KimaSpacing.lg)
        .background(KimaColor.surface, in: RoundedRectangle(cornerRadius: KimaRadius.card))
    }

    private func stepBadge(complete: Bool) -> some View {
        ZStack {
            Circle()
                .fill(complete ? KimaColor.fillQuiet : KimaColor.surfaceRaised)
                .frame(width: 20, height: 20)
            if complete {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(KimaColor.textPrimary)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("artist info and artwork keep loading in the background.")
                .font(KimaType.caption).foregroundStyle(KimaColor.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: KimaSpacing.sm)
            Button("skip") { vm.complete() }
                .font(KimaType.caption).foregroundStyle(KimaColor.textMuted)
                .kimaHitTarget()
        }
        .padding(.horizontal, KimaSpacing.lg)
        .padding(.vertical, KimaSpacing.sm)
    }
}

#Preview {
    NavigationStack {
        SyncProgressView(
            server: KimaServer(baseURL: URL(string: "https://kima.example.com")!),
            host: "kima.example.com",
            onComplete: {}
        )
    }
}
