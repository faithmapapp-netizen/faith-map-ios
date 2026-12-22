import SwiftUI

/// Today's Verse reader: the full verse text for the user's own
/// track, with its translation label. Reading is free for everyone,
/// including guests — this screen is never gated.
struct TodayVerseView: View {
    @EnvironmentObject var store: WatchStore
    @EnvironmentObject var link: WatchLink

    var body: some View {
        ScrollView {
            if let verse = store.payload?.verse {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Today's Verse")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(WatchPalette.accent)
                    Text(verse.text)
                        .font(.system(.body, design: .serif))
                    Text(verse.reference)
                        .font(.caption)
                        .fontWeight(.semibold)
                    Text(verse.translationLabel)
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                    if let source = verse.sourceLabel, !source.isEmpty {
                        Text("From \(source)")
                            .font(.caption2)
                            .foregroundColor(WatchPalette.secondary)
                    }
                    if let thought = verse.thought, !thought.isEmpty {
                        Text(thought)
                            .font(.caption)
                            .foregroundColor(WatchPalette.secondary)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if store.isLoading {
                ProgressView()
            } else {
                VStack(spacing: 6) {
                    Text("Faith Map")
                        .font(.headline)
                    Text("Today's verse could not be loaded. Your verse is never replaced with another tradition's.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .watchPalette()
        .navigationTitle("Today's Verse")
    }
}
