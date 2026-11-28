import HermesChat
import SwiftUI
import WidgetKit

@main
struct HermesWidgets: WidgetBundle {
    var body: some Widget {
        NewConversationWidget()
    }
}

/// Opens the app on an empty conversation (`AppLink.newConversation`). It shows nothing from the instance, so its
/// timeline is a single entry that never changes.
struct NewConversationWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.hermes.widget.new-conversation", provider: Provider()) { _ in
            NewConversationWidgetView()
                .widgetURL(AppLink.newConversation.url)
                .containerBackground(for: .widget) {
                    Color.black
                }
        }
        .configurationDisplayName("New Conversation")
        .description("Starts a new conversation with Hermes.")
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
            [.systemSmall, .accessoryCircular, .accessoryRectangular]
        #else
            [.systemSmall]
        #endif
    }
}

struct Provider: TimelineProvider {
    struct Entry: TimelineEntry {
        let date: Date
    }

    func placeholder(in context: Context) -> Entry {
        Entry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

struct NewConversationWidgetView: View {
    @Environment(\.widgetFamily) private var family

    /// The app's accent colour (`AccentColor` in the app's assets).
    private static let accent = Color(red: 0.980, green: 0.443, blue: 0.047)

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "square.and.pencil")
                    .font(.title2)
            }
            .accessibilityLabel("New conversation")
        case .accessoryRectangular:
            Label("New conversation", systemImage: "square.and.pencil")
                .font(.headline)
                .widgetAccentable()
        default:
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Self.accent)
                    .widgetAccentable()
                Spacer(minLength: 0)
                Text("Hermes")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("New conversation")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

#Preview("Small", as: .systemSmall) {
    NewConversationWidget()
} timeline: {
    Provider.Entry(date: .now)
}
