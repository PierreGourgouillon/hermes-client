import HermesAPI
import HermesChat
import SwiftUI

/// The recurring Scheduled Tasks of the instance: the "Scheduled" tab on iPhone, a content of the sidebar on
/// iPad and Mac. One row per task; a task opens its screen (`ScheduledTaskView`).
///
/// The sidebar may be unable to serve them (too old, or without push notifications): the screen then says why.
/// It reloads when it shows and when pulled down; a reload that fails keeps the last list, with a Retry row.
struct ScheduledTasksView: View {
    let browser: ConversationBrowser
    /// When provided (Mac sidebar), tapping a task calls it instead of pushing a navigation link.
    var onOpenTask: ((String) -> Void)? = nil

    var body: some View {
        List {
            if let list = browser.scheduledTasks, list.availability != .sidecarTooOld,
               list.availability != .pushNotConfigured
            {
                if list.hasLoaded, case .failed(let error) = list.state {
                    RefreshFailedRow(reason: error.errorDescription, retry: reload)
                        .listRowSeparator(.hidden)
                }
                ForEach(list.tasks) { task in
                    row(task)
                }
            }
        }
        .sobreListStyle()
        .overlay { status }
        .refreshable { await browser.reloadScheduledTasks() }
        .navigationTitle("Scheduled Tasks")
        // Each time the screen shows, not once per browser: tasks are created and run while it is away.
        .task { await browser.reloadScheduledTasks() }
    }

    /// What covers the list when it has no task to show: why the tasks are not available, the first load, its
    /// failure, or that there is no task yet.
    @ViewBuilder
    private var status: some View {
        if let list = browser.scheduledTasks {
            switch list.availability {
            case .sidecarTooOld:
                ContentUnavailableView {
                    Label("Not available yet", systemImage: "arrow.down.circle")
                } description: {
                    Text("Scheduled Tasks need a newer sidecar. Update the sidecar of this instance.")
                }
            case .pushNotConfigured:
                ContentUnavailableView {
                    Label("Notifications are not set up", systemImage: "bell.slash")
                } description: {
                    Text("Scheduled Tasks need push notifications configured on the sidecar of this instance.")
                }
            case .unknown, .available:
                if !list.hasLoaded {
                    if case .failed(let error) = list.state {
                        ContentUnavailableView {
                            Label("The scheduled tasks could not be loaded", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(error.errorDescription ?? "The request failed.")
                        } actions: {
                            Button("Retry", action: reload)
                        }
                    } else {
                        ProgressView()
                    }
                } else if list.tasks.isEmpty {
                    ContentUnavailableView {
                        Label("No Scheduled Tasks", systemImage: "clock")
                    } description: {
                        Text("Ask the agent in a conversation, for example “Send me a summary of my mail every morning at 8”.")
                    }
                }
            }
        }
    }

    private func row(_ task: RecurringTask) -> some View {
        Group {
            if let onOpenTask {
                Button {
                    onOpenTask(task.id)
                } label: {
                    ScheduledTaskRow(task: task)
                        .modifier(SelectableRow(isSelectable: true, isSelected: false))
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: SidebarItem.scheduledTask(task.id)) {
                    ScheduledTaskRow(task: task)
                }
            }
        }
    }

    private func reload() {
        Task { await browser.reloadScheduledTasks() }
    }
}

/// One task of the list: its name, its schedule in words, and its next run or that it is paused.
struct ScheduledTaskRow: View {
    let task: RecurringTask

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(task.name.isEmpty ? ScheduledTask.placeholderName : task.name)
                    .font(.headline)
                    .lineLimit(1)
                if task.paused {
                    PausedBadge()
                }
            }
            Text(task.scheduleWords)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if !task.paused, let next = task.nextRunAt {
                Text("Next: \(next.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

struct PausedBadge: View {
    var body: some View {
        Text("Paused")
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.orange.opacity(0.2), in: .capsule)
            .foregroundStyle(.orange)
    }
}

/// Shown above a list that could not be refreshed: the list on screen is the last one loaded.
struct RefreshFailedRow: View {
    let reason: String?
    let retry: () -> Void

    var body: some View {
        HStack {
            Label {
                Text("Could not refresh. \(reason ?? "")")
                    .font(.footnote)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .foregroundStyle(.secondary)
            Spacer()
            Button("Retry", action: retry)
                .buttonStyle(.borderless)
                .font(.footnote)
        }
    }
}

/// The screen of one recurring Scheduled Task: when it runs, then its Runs, most recent first. A Run opens its
/// conversation: pushed on iPhone, in the detail column on iPad and Mac.
struct ScheduledTaskView: View {
    let browser: ConversationBrowser
    let taskID: String
    /// When provided (Mac / iPad split view), tapping a Run selects it instead of pushing.
    var onSelectSession: ((RemoteSession) -> Void)? = nil

    private var task: RecurringTask? {
        browser.scheduledTasks?.task(id: taskID)
    }

    var body: some View {
        Group {
            if let task {
                List {
                    scheduleSection(task)
                    runsSection(task)
                }
                .refreshable { await browser.reloadScheduledTasks() }
                .navigationTitle(task.name.isEmpty ? ScheduledTask.placeholderName : task.name)
                .inlineNavigationTitle()
                // Again when a Run arrives: its session may not be in the loaded pages.
                .task(id: task.runs.map(\.conversationID)) {
                    await browser.loadRuns(of: task)
                }
            } else {
                ContentUnavailableView("This task no longer exists", systemImage: "clock.badge.xmark")
            }
        }
    }

    private func scheduleSection(_ task: RecurringTask) -> some View {
        Section {
            LabeledContent("Schedule", value: task.scheduleWords)
            if task.paused {
                LabeledContent("Next run") { PausedBadge() }
            } else {
                LabeledContent(
                    "Next run", value: task.nextRunAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown"
                )
            }
        }
    }

    private func runsSection(_ task: RecurringTask) -> some View {
        Section("Runs") {
            if task.runs.isEmpty {
                Text("No Run yet. A Run shows here once it has ended.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(task.runs) { run in
                runRow(run)
            }
        }
    }

    /// A Run whose session is not loaded yet (or is gone from the instance) shows without a way to open it.
    @ViewBuilder
    private func runRow(_ run: TaskRun) -> some View {
        if let session = browser.session(for: run) {
            let content = TaskRunRow(
                run: run, isReplied: session.id != run.conversationID,
                preview: browser.remoteSessions.replyPreview(of: session.id)
            )
            .task(id: session.id) {
                if run.outcome == .replied {
                    await browser.remoteSessions.loadReplyPreview(of: session.id)
                }
            }
            if let onSelectSession {
                Button {
                    onSelectSession(session)
                } label: {
                    content.modifier(
                        SelectableRow(isSelectable: true, isSelected: browser.selectedSessionID == session.id)
                    )
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: SidebarItem.session(session.id)) {
                    content
                }
            }
        } else {
            TaskRunRow(run: run, isReplied: false, preview: nil)
                .foregroundStyle(.secondary)
        }
    }
}

/// One Run: when it ended, a mark when the user replied to it, and the start of what it said.
struct TaskRunRow: View {
    let run: TaskRun
    let isReplied: Bool
    let preview: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(run.endedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Run")
                    .font(.subheadline.weight(.medium))
                if isReplied {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Replied")
                }
            }
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    private var text: String {
        if run.outcome == .noReply { return "No message" }
        return preview ?? "…"
    }
}
