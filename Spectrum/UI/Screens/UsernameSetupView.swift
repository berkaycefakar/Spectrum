import SwiftUI
import Supabase

/// Shown once, right after an Apple or Google sign-up, and to any existing account that never
/// got a username. Without one a person can't be found in search and is credited as
/// "Anonymous" on everything they log.
struct UsernameSetupView: View {
    @ObservedObject private var session = SessionStore.shared
    @State private var name = ""
    @State private var status: Status = .idle
    @State private var isSaving = false
    @State private var checkTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    private enum Status: Equatable {
        case idle, checking, available, taken
        case invalid(String)
        case failed(String)
    }

    private var cleaned: String { name.trimmingCharacters(in: .whitespaces).lowercased() }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [Color.spectrumAccent.opacity(0.22), .clear],
                           center: .top, startRadius: 10, endRadius: 420)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                Spacer().frame(height: 40)
                Text("Pick a username", bundle: appStringsBundle)
                    .font(.system(size: 34, weight: .heavy))
                    .foregroundStyle(.white)
                Text("It's how friends find and follow you. You can change it later in Edit Profile.", bundle: appStringsBundle)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.65))

                HStack(spacing: 6) {
                    Text("@").font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
                    TextField("", text: $name, prompt: Text("username", bundle: appStringsBundle).foregroundStyle(.white.opacity(0.3)))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                        .submitLabel(.done)
                        .focused($focused)
                        .onSubmit(save)
                    statusIcon
                }
                .padding(.horizontal, 16)
                .frame(height: 56)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(borderColor, lineWidth: 1))

                statusText
                    .font(.footnote)
                    .frame(minHeight: 20, alignment: .topLeading)

                Spacer()

                Button(action: save) {
                    ZStack {
                        if isSaving { ProgressView().tint(.black) }
                        else { Text("Continue", bundle: appStringsBundle).font(.headline) }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(canSave ? Color.white : Color.white.opacity(0.25), in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(.black)
                }
                .disabled(!canSave)
                .padding(.bottom, 12)
            }
            .padding(.horizontal, 24)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if name.isEmpty, let suggestion = Self.suggestion(from: session.suggestedUsername) {
                name = suggestion
            }
            focused = true
        }
        .onChange(of: name) { _, _ in scheduleCheck() }
    }

    private var canSave: Bool { status == .available && !isSaving }

    private var borderColor: Color {
        switch status {
        case .available: return .green.opacity(0.6)
        case .taken, .invalid, .failed: return .red.opacity(0.6)
        default: return .white.opacity(0.12)
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch status {
        case .checking: ProgressView().tint(.white)
        case .available: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .taken, .invalid: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        default: EmptyView()
        }
    }

    @ViewBuilder private var statusText: some View {
        switch status {
        case .available: Text("@\(cleaned) is yours if you want it.", bundle: appStringsBundle).foregroundStyle(.green)
        case .taken: Text("That username is already taken. Try another one.", bundle: appStringsBundle).foregroundStyle(.red)
        case .invalid(let message), .failed(let message): Text(message).foregroundStyle(.red)
        default: Text("Letters, numbers, \"_\" and \".\" — 3 to 20 characters.", bundle: appStringsBundle).foregroundStyle(.white.opacity(0.45))
        }
    }

    /// Debounced so typing doesn't fire a query per keystroke.
    private func scheduleCheck() {
        checkTask?.cancel()
        let candidate = cleaned
        if candidate.isEmpty { status = .idle; return }
        if let problem = SupabaseManager.usernameProblem(candidate) { status = .invalid(problem); return }
        status = .checking
        guard let userId = session.currentUser?.id else { return }
        checkTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let free = try? await SupabaseManager.shared.isUsernameAvailable(candidate, excluding: userId)
            guard !Task.isCancelled, candidate == cleaned else { return }
            switch free {
            case true?: status = .available
            case false?: status = .taken
            case nil: status = .failed(String(localized: "Couldn't check that name. Check your connection.", bundle: appStringsBundle))
            }
        }
    }

    private func save() {
        guard canSave, let userId = session.currentUser?.id else { return }
        let chosen = cleaned
        isSaving = true
        Task {
            do {
                try await SupabaseManager.shared.setUsername(userId: userId, username: chosen)
                await session.refreshProfile()
            } catch {
                let message = error.localizedDescription
                if message.contains("duplicate key") || message.contains("username") && message.contains("key") {
                    status = .taken
                } else {
                    status = .failed(message)
                }
            }
            isSaving = false
        }
    }

    /// "Berkay Cefakar" → "berkaycefakar". Never derived from the email address: a username
    /// is public, and the local part of an email often is someone's full name or worse.
    static func suggestion(from raw: String?) -> String? {
        guard let raw else { return nil }
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
            .replacingOccurrences(of: "ı", with: "i")
        let name = String(folded.lowercased().filter { ("a"..."z").contains(String($0)) || $0.isNumber || $0 == "_" || $0 == "." }.prefix(20))
        return name.count >= 3 ? name : nil
    }
}
