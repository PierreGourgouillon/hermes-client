# ADR 0002: A tab bar on iPhone, for the Scheduled Tasks

## Status
Accepted. Amends ADR 0001 (platform-isolated navigation): its compact layout is now one of two tabs.

## Context
The recurring Scheduled Tasks of the instance get a place of their own in the app: each task with its Runs under it, instead of one conversation per Run in Recents. On iPhone the whole app was a single `NavigationStack` (the list, a project screen, a chat), with no place for a second top-level destination.

## Decision
1. **Compact width (iPhone)**: a tab bar with two tabs, each its own `NavigationStack` with a typed path of `SidebarItem`s. "Conversations" is the stack of ADR 0001. "Scheduled" holds the list of tasks, then a task's screen, then one of its Runs. The tab bar is hidden while a conversation is open, so the composer keeps its place.
2. **The tab bar is kept with a single tab** when no sidecar is set (there are then no Scheduled Tasks), rather than changing the shape of the app with the settings.
3. **Regular width (iPad, Mac)**: no tab bar. A "Scheduled Tasks" row at the top of the sidebar opens the list of tasks inside the sidebar, the way a project opens (pushed on iPad, swapped in with a back row on macOS); a Run opens in the detail column.
4. **One source of truth, still**: `ConversationBrowser` gains `section` (conversations or scheduled tasks) and `openedTaskID`. The selected tab is the browser's section. The open conversation belongs to the section in front: a Run opened from its task shows over that task (`openRemote(_:inTask:)`), so that going back leads to the task's other Runs, also when a notification opened it.

## Considered Options
- **A section in the list, between Projects and Recents**: rejected; with a few tasks and their Runs the list no longer shows the conversations, and there is no room for a task's own screen.
- **A tab bar on every platform**: rejected; iPad and Mac already have a sidebar, and a tab bar above it makes two levels of navigation for two entries.
- **Hiding the tab bar without a sidecar**: rejected; the layout of the whole app would depend on a setting.

## Consequences
- The Conversations stack ignores path changes while the Scheduled tab is in front: the open conversation is then a Run, which is not its own to close.
- Each tab keeps its place: the open project and the open task are independent, and switching tabs returns to where the tab was left.
- The paths are rebuilt from the browser in every layout, as before, so switching size class on iPad still lands on the same screen.
