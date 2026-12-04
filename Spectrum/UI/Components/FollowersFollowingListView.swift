import SwiftUI
import Auth

struct FollowersFollowingListView: View {
    let title: String
    let profiles: [Profile]
    /// True for your own Followers list, where every row would say "Follows you".
    var hidesFollowsYou: Bool = false

    /// Who follows the signed-in user. Shared rather than @State: the sheet's content gets
    /// rebuilt while the profile behind it reloads, which reset per-view state to empty.
    private var store = MyFollowersStore.shared
    
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                
                if profiles.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.3))
                        
                        Text("No users yet")
                            .foregroundStyle(.white.opacity(0.6))
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(profiles) { profile in
                                UserRow(
                                    profile: profile,
                                    followsYou: !hidesFollowsYou && profile.id != store.myId && store.ids.contains(profile.id)
                                )
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // UserRow links by AppRoute; without the destinations this sheet's own stack
            // had nowhere to go, so tapping a person did nothing.
            .appRouteDestinations()
            .task {
                guard !hidesFollowsYou else { return }
                await store.refresh()
            }
        }
    }
}

/// Ids of everyone following the signed-in user, for the "Follows you" tags.
@MainActor @Observable
final class MyFollowersStore {
    static let shared = MyFollowersStore()
    private(set) var ids: Set<UUID> = []
    private(set) var myId: UUID?

    func refresh() async {
        #if DEBUG
        if DemoMode.isOn {
            myId = DemoData.me.id
            ids = Set(DemoData.followers.map(\.id))
            return
        }
        #endif
        guard let me = try? await SupabaseManager.shared.getCurrentUser() else { return }
        myId = me.id
        if let fresh = try? await SupabaseManager.shared.followerIds(userId: me.id) { ids = Set(fresh) }
    }
}

#Preview {
    FollowersFollowingListView(
        title: "Followers",
        profiles: [
            Profile(id: UUID(), username: "testuser", avatarUrl: nil, bio: "Music fan")
        ]
    )
}

