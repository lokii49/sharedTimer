//
//  ContentView.swift
//  sharedTimer
//

import AppIntents
import CoreSpotlight
import SwiftUI
import os
import UIKit

struct ContentView: View {
    @State private var navigationPath: [String] = []
    @State private var timers: [TimerPayload] = TimerStore.loadAll()
    @State private var showingNewSequence = false
    /// Glass Room (stage 1): the iPhone's tabs. iPad keeps its split view for now.
    @State private var selectedTab: AppTab = .mine
    /// The Shared tab's own stack: Back from a timer opened there returns to Shared.
    @State private var sharedPath: [String] = []
    /// Who is on each shared timer and who changed it last, read from the App Group off
    /// the main thread (Mine's cards and the Shared tab).
    @State private var sharedSnapshot = SharedRoom.Snapshot()
    @State private var sharedLoaded = false
    @State private var sharedReloads = 0
    @State private var showingHowInvites = false
    @State private var showingPickToShare = false
    /// The New Timer / New Countdown sheet to open. G2's "From Calendar" rides in the
    /// request itself: a separate flag beside the item reached the sheet stale on iPad
    /// (seen 2026-12-18), so the import never opened there.
    @State private var pendingNew: NewTimerRequest?
    /// G2: the glass New panel above the tab bar (iPhone).
    @State private var showingNewMenu = false
    /// 1.0.18 typing bar: what's typed in the New panel, and whether its keyboard is up.
    @State private var quickText = ""
    @FocusState private var quickFocused: Bool
    /// The on-screen keyboard is up (none with a hardware keyboard, focused or not).
    @State private var keyboardUp = false
    /// iPad's + (owner's pick 2, 2026-12-26): the iPhone's panel, in a popover.
    @State private var showingNewPopover = false
    /// The narrow iPad's toolbar + (sidebar folded). Its own flag: two popovers on one
    /// binding both tried to present and neither showed (11-inch, 2026-12-26).
    @State private var showingNewToolbarPopover = false
    /// iPhone: a Mine card zooms into its timer screen, as Photos and the App Store do.
    @Namespace private var cardZoom
    /// iPad: all three columns when the window is wide (G13); list + detail when it's
    /// narrow (portrait, Split View), with the sidebar behind Show Sidebar and closed
    /// again by a pick. Chosen by width, never left to `.automatic`.
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var wideSplit = true
    /// iPhone Duo (DuoPosture.swift): the whole screen's size for the DEBUG readout,
    /// and the list pane's frame, which toasts, the banner and the New panel keep to.
    @State private var rootSize: CGSize = .zero
    @State private var duoListFrame: CGRect = .zero
    /// The list pane's own safe area (open Duo): `DuoPaneSafeArea`.
    @State private var duoListInsets: EdgeInsets?
    @State private var launchRoutineRan = false
    @State private var deletingDaysSinceID: String?
    /// A link or Quick Action that would present a sheet while another is open waits for
    /// it to close (UI audit B5; owner, 2026-12-17). Seen on iOS 27.2 with the system
    /// opening the link: Settings (a sheet on another view) was closed for the offer;
    /// New Timer happened to hold it until closed. One slot: a later one replaces it.
    @State private var waitingOpen: WaitingOpen?
    @State private var waitingDrain: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sharingPayload: TimerPayload?
    /// A People sheet about to open (`openPeople`, after the previous one closes): a
    /// second tap for it meanwhile (foreground plus the posted notification) is a no-op.
    @State private var openingPeopleID: String?
    @State private var editingPayload: TimerPayload?
    /// The row whose context-menu "Custom…" add-time picker is open.
    @State private var customExtendPayload: TimerPayload?
    /// The share being managed from a row's context menu (UICloudSharingController).
    @State private var managedShare: (item: CloudShareItem, timerID: String)?
    /// A shared timer this device owns, waiting for "Delete for Everyone" to be confirmed.
    @State private var deleteForEveryonePayload: TimerPayload?
    @State private var showingWhatsNew = false
    /// Offers whose live link couldn't join yet (offline): the sheet says it adds a copy
    /// that joins later.
    @State private var joinProblems: [String: AddSharedTimerSheet.JoinProblem] = [:]
    @State private var showingSettings = false
    /// Set by any deep link (URL, Spotlight, Quick Action) this launch: the person came
    /// for something specific, so the What's New tour stays out of the way.
    @State private var deepLinkArrived = false
    /// When the list first appeared (this launch).
    @State private var appearedAt = Date()
    @State private var incomingPayload: TimerPayload?
    /// A link to a per-person share this account isn't on: Ask to Join instead of Add.
    /// Ask to Join, with the timer it's for: one item, so the sheet never reads a
    /// preview set beside it stale (the iPad From Calendar lesson, 2026-12-18).
    @State private var accessRequest: AskToJoinRequest?
    /// Live shares the person dismissed without adding. `acceptShare` runs before they
    /// decide (so the sheet shows the authoritative state), which joins the share zone —
    /// without leaving again, the declined timer appeared on the next pull anyway.
    @State private var declinedShareIDs: Set<String> = []
    /// Offered with no CloudLink and no stored copy: an owner link that appears for one
    /// was set by this offer's accept, and Not Now drops it (see `leaveDeclinedShares`).
    @State private var freshOfferIDs: Set<String> = []
    /// Offers the person answered with the Not Now button (not a swipe, not a second
    /// link replacing the sheet): owner's pick 1A.
    @State private var notNowTapped: Set<String> = []
    /// Accepts in flight per offered id (this process; a re-tap of the same link runs a
    /// second): the sheet can't be swiped away meanwhile, or a swipe left the person
    /// joined and hidden once the accept landed (pick C).
    @State private var acceptingOffers: [String: Int] = [:]
    /// Offers declined (Not Now, a second link) while their accept may still be waiting
    /// for iCloud: read by `acceptShare(stillWanted:)` off the main thread, so a
    /// declined offer's accept stops before it joins (audit 2026-12-20 #1: one still in
    /// flight joined after the person had said no, then left). A new offer of the id clears it.
    static let withdrawnOffers = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    /// Offers settled as hidden only (a swipe, a replaced sheet, a share already joined):
    /// an accept landing afterwards re-links the share, and must hide it again, never
    /// leave it (audit 2026-12-20).
    @State private var hiddenOffers: Set<String> = []
    /// When a link last arrived: the launch's re-offer gives way to it.
    @State private var lastLinkAt: Date?
    @State private var lastOfferedShareID: String?
    /// The offered timer the person tapped Add for — anything else offered was declined,
    /// even when a pull already stored it while the sheet was up.
    @State private var addedOfferID: String?
    /// The last removed timer, for the Undo toast (local timers and ones shared with
    /// this phone; "Delete for Everyone" has its own confirmation instead).
    @State private var undoableDeletion: TimerPayload?
    @State private var undoableAcknowledged = false
    /// The removal leaves a share once Undo is over (a timer shared with this person):
    /// the toast says getting it back later goes through the owner.
    @State private var undoableLeavesShare = false
    /// What `TimerStore.delete` clears and Undo puts back (removal audit #5, #8).
    @State private var undoableReadOnly = false
    @State private var undoableHadLink = false
    @State private var undoableSeenEnd: Date?
    /// Undo found the shared timer deleted by its owner meanwhile (F11): its label, shown
    /// for a few seconds in place of the Undo toast.
    @State private var ownerDeletedLabel: String?
    /// The timer was this person's own, deleted from another of their devices: the note
    /// says so instead of "by the owner" (cross-check).
    @State private var deletedOnOtherDevice = false
    /// Requests to join this phone is waiting on (Shared tab, E3).
    @State private var waitingRequests: [SharedRoom.Waiting] = []
    /// The What's New tour is about to show (its 0.6 s wait).
    @State private var whatsNewWaiting = false
    /// One-line notes shown one after another at the bottom (E3 "You're in", E4).
    @State private var sharingNotes: [String] = []
    /// N5: this phone's tags and notes, and the list filter (view state only — a stale
    /// stored filter would hide a ringing timer on the next launch).
    @State private var organizer = TimerTagStore.load()
    @State private var tagFilter: String?
    /// N6 / N7: days-since counts and the stopwatch (CountUps.swift — not timers).
    @State private var countUps = CountUpStore.load()
    @State private var showingNewDaysSince = false
    @State private var showingNewCelebration = false
    /// 1.0.18 Ready at: plans on this phone (ReadyPlan.swift — not timers).
    @State private var readyPlans = ReadyPlanStore.all()
    @State private var showingNewPlan = false
    @State private var openPlan: ReadyPlanRequest?
    /// A celebration that just reached zero (or did while away, within the hour): its
    /// moment covers the app until Done or Back.
    @State private var celebrating: TimerPayload?
    @State private var celebrationWait: Task<Void, Never>?
    @State private var openDaysSinceID: String?
    @State private var showingStopwatch = false
    @State private var taggingPayload: TimerPayload?
    @State private var newTagName = ""
    @State private var undoTask: Task<Void, Never>?
    @State private var showingNamePrompt = false
    @State private var nameInput: String = ""
    @State private var pendingNameCompletion: (() -> Void)?
    /// Timers observed still running (not yet expired) on some prior tick — an
    /// already-expired timer loaded from the store (stale finish, or one that
    /// arrived via CloudKit already done) never enters this set, so it can't be
    /// mistaken for a fresh zero-crossing and blare the alarm on launch.
    @State private var armedIDs: Set<String> = []
    /// Same self-initializing pattern as `armedIDs`: starts empty, so the first tick
    /// after launch only records "already pending," never spuriously treats a payload
    /// that was pending before the app ever opened as "just started."
    @State private var pendingIDs: Set<String> = []
    @State private var showingNotificationPermissionAlert = false
    @ObservedObject private var alarm = AlarmPlayer.shared
    /// The timer whose finish started the in-app loop, as it was then: a sequence phase
    /// or repeating countdown has moved on by the next tick, so the store no longer reads
    /// it as finished and the banner named another timer, or none (audit A5).
    @ObservedObject private var ringing = InAppRinging.shared
    @ObservedObject private var vibration = VibrationPlayer.shared
    @Environment(\.scenePhase) private var scenePhase

    // No list-wide TimelineView: it re-filtered, re-sorted and rebuilt every row
    // (swipe/context menus included — their closures aren't lazy) every second.
    // Each card ticks on its own (`LiveSkyCard`); the list re-evaluates only when
    // `timers`, `armedIDs` or `pendingIDs` change — a finish or a scheduled start.
    /// Opens New Timer / New Countdown. The calendar flag is set on every opening: reset
    /// in the previous sheet's onDismiss, it landed after a quick next pick and dropped
    /// From Calendar's import.
    private func openNew(_ kind: TimerKind, fromCalendar: Bool = false) {
        pendingNew = NewTimerRequest(kind: kind, fromCalendar: kind == .countdown && fromCalendar)
    }

    /// Each listed timer's id with its section, in list order.
    private func listOrderKey(at now: Date) -> [String] {
        let listed = organizer.filter(timers, tagID: tagFilter).shown
        let pending = listed.filter { $0.isPending(at: now) }
            .sorted { ($0.scheduledStartDate ?? .distantFuture) < ($1.scheduledStartDate ?? .distantFuture) }
        let active = listed.filter { !$0.isFinished && !$0.isPending(at: now) }.sorted { $0.endDate < $1.endDate }
        let expired = listed.filter { $0.isFinished }.sorted { $0.endDate > $1.endDate }
        return active.map { "a" + $0.id } + pending.map { "p" + $0.id } + expired.map { "f" + $0.id }
    }

    private var timerList: some View {
        let now = Date()
        return Group {
                if timers.isEmpty && countUps.daysSince.isEmpty && countUps.stopwatch == nil && currentPlans(at: now).isEmpty {
                    emptyState
                } else {
                    List {
                        // isFinished, not isExpired: a timer paused exactly at zero is
                        // still "paused" for alarm purposes, but reads as Finished here
                        // rather than sitting in Active forever. Pending gets its own
                        // section (it hasn't started, semantically not "Active" yet)
                        // sorted by start date, soonest first.
                        let split = organizer.filter(timers, tagID: tagFilter)
                        let listed = split.shown
                        // In-app header D: "5 running · Pasta ends 3:44 PM" under the
                        // title, above the tag chips; it counts only what the filter shows.
                        // (`navigationSubtitle` drops its two colours, so it's a row.)
                        // Hidden while nothing runs (the list redraws when a timer ends).
                        if GlassRoom.statusLine(for: listed, at: now) != nil {
                            MineStatusLine(shown: listed)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 4, trailing: 20))
                        }
                        // iPad's sidebar lists the tags (G13).
                        if !organizer.tags.isEmpty && !isRegular {
                            TagFilterBar(tags: organizer.tags, selection: $tagFilter, onRename: renameTag, onDelete: deleteTag)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 4, trailing: 12))
                        }
                        if tagFilter == nil { readyPlanSection(at: now) }
                        if tagFilter == nil { countUpSections }
                        if listed.isEmpty && tagFilter != nil {
                            // A filter that matches nothing: its own small note, not the
                            // first-run quick start.
                            Text("No timers with this tag.")
                                .font(.subheadline)
                                .foregroundStyle(Sky.roomInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                        let pending = listed.filter { $0.isPending(at: now) }
                            .sorted { ($0.scheduledStartDate ?? .distantFuture) < ($1.scheduledStartDate ?? .distantFuture) }
                        let active = listed.filter { !$0.isFinished && !$0.isPending(at: now) }.sorted { $0.endDate < $1.endDate }
                        let expired = listed.filter { $0.isFinished }.sorted { $0.endDate > $1.endDate }

                        if !active.isEmpty {
                            Section {
                                ForEach(active) { row(for: $0) }
                            } header: {
                                Text("Active").glassSectionTitle()
                                    // Pick C: the first heading sits closer to the
                                    // status line (34 → 26 pt).
                                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 6, trailing: 20))
                            }
                        }
                        if !pending.isEmpty {
                            Section {
                                ForEach(pending) { row(for: $0) }
                            } header: {
                                Text("Scheduled").glassSectionTitle()
                            }
                        }
                        if !expired.isEmpty {
                            Section {
                                ForEach(expired) { row(for: $0) }
                            } header: {
                                Text("Finished").glassSectionTitle()
                            }
                        }
                        if !split.hidden.isEmpty {
                            otherTagsRow(split.hidden)
                        }
                    }
                    .listStyle(.plain)
                    // Rows are as tall as their content: the 44 pt default left the
                    // status line's row 30 pt of empty space (owner's pick C, 2026-12-25).
                    .environment(\.defaultMinListRowHeight, 0)
                    .scrollContentBackground(.hidden)
                    .background(GlassRoomBackground())
                    // Rows glide between Active, Scheduled and Finished. Keyed on the
                    // order alone, so the 1 s tick and in-place changes don't animate.
                    .animation(GlassMotion.list(reduceMotion), value: listOrderKey(at: now))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: TimerTagStore.changed)) { _ in
                organizer = TimerTagStore.load()
            }
            .onReceive(NotificationCenter.default.publisher(for: CountUpStore.changed)) { _ in
                countUps = CountUpStore.load()
            }
            .alert("New Tag", isPresented: Binding(get: { taggingPayload != nil }, set: { if !$0 { taggingPayload = nil } })) {
                TextField("Name", text: $newTagName)
                Button("Add") {
                    guard let payload = taggingPayload else { return }
                    TimerTagStore.update { organizer in
                        if let tag = organizer.addTag(named: newTagName), !(organizer.tagsByTimer[payload.id] ?? []).contains(tag.id) {
                            organizer.toggle(tagID: tag.id, for: payload.id)
                        }
                    }
                    organizer = TimerTagStore.load()
                    taggingPayload = nil
                }
                Button("Cancel", role: .cancel) { taggingPayload = nil }
            }
    }

    /// Tags and notes of timers no longer stored. Only with a complete store, and never
    /// in the test host (the suites swap the real store out — a prune there would wipe
    /// the person's notes on their own phone).
    private func pruneTagsAndNotes() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              TimerStore.hasStoredData, let stored = TimerStore.loadAllIfComplete() else { return }
        // A removal with Undo still offered (here, or in Messages) keeps its tags, note,
        // photo and reminders: a Control Center pull ran this, and Undo brought the
        // timer back without them (removal audit #4).
        let kept = Self.pruneKeeps(stored: stored.map(\.id), undoable: undoableDeletion?.id,
                                   undoPending: CloudLinkStore.undoPendingIDs())
        TimerTagStore.update { $0.prune(keeping: kept) }
        TimerPhotos.prune(keeping: kept, backfillInBackground: true)
        TimerReminders.prune(keeping: kept)
        // Never the test alarm's id (Settings → Test my alarm), which no timer stores.
        TimerStore.pruneIDSets(keeping: Set(stored.map(\.id)).union([AlarmController.testAlarmTimerID]))
    }

    /// A timer gone from the store without this screen removing it: once any Undo
    /// window (Messages) has passed and it's still gone, its alerts and card go too.
    /// The link is Messages' to handle (its removal leaves or deletes it).
    private func tearDownIfStillGone(_ id: String) {
        Task { @MainActor in
            if CloudLinkStore.isUndoPending(timerID: id) {
                try? await Task.sleep(for: .seconds(CloudLinkStore.undoPendingLifetime + 1))
            }
            guard undoableDeletion?.id != id, !TimerStore.loadAll().contains(where: { $0.id == id }) else { return }
            TimerReminders.cancel(id: id)
            AlarmController.clear(id: id)
            LiveActivityController.end(id: id)
        }
    }

    static func pruneKeeps(stored: [String], undoable: String?, undoPending: Set<String>) -> Set<String> {
        Set(stored).union(undoPending).union(undoable.map { [$0] } ?? [])
    }

    /// Plans still worth showing, soonest ready first.
    private func currentPlans(at now: Date) -> [ReadyPlan] {
        let stored = storedByID
        return readyPlans.filter { $0.isCurrent(at: now, timers: stored) }.sorted { $0.readyAt < $1.readyAt }
    }

    /// The list's timers by id, for the plans' rules (a paused or extended item).
    private var storedByID: [String: TimerPayload] {
        Dictionary(timers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Opens the plan a start notification's tap asked for, once nothing is in the way.
    private func openPendingPlan() {
        guard let id = ReadyPlanStore.pendingOpenID else { return }
        ReadyPlanStore.pendingOpenID = nil
        guard ReadyPlanStore.plan(id: id) != nil else { return }
        readyPlans = ReadyPlanStore.all()
        selectedTab = .mine
        if openPlan?.id != id { openPlan = ReadyPlanRequest(id: id) }
    }

    /// Way in 1 (owner's pick, 2026-12-26): each running plan is a row at the top of Mine.
    @ViewBuilder private func readyPlanSection(at now: Date) -> some View {
        let plans = currentPlans(at: now)
        if !plans.isEmpty {
            Section {
                ForEach(plans) { plan in
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        ReadyPlanRow(plan: plan, now: context.date, timers: storedByID)
                    }
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { openPlan = ReadyPlanRequest(id: plan.id) }
                    .accessibilityIdentifier("planRow-\(plan.name)")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
            } header: {
                Text("Ready at").glassSectionTitle()
            }
        }
    }

    /// A new plan: stored, then its start alarms armed.
    private func makePlan(_ plan: ReadyPlan) {
        ReadyPlanStore.save(plan)
        readyPlans = ReadyPlanStore.all()
        selectedTab = .mine
        Task {
            let result = await AlarmController.armPlanStarts(plan)
            await ReadyPlanNotifications.schedule(plan, skipping: result.covered)
        }
    }

    /// Plans re-read and re-armed (foreground): alarms AlarmKit dropped come back, and
    /// a plan made while alarms were off moves onto them once they're allowed.
    private func refreshPlans() {
        ReadyPlanStore.prune()
        readyPlans = ReadyPlanStore.all()
        let plans = readyPlans
        Task {
            for plan in plans where !plan.waiting.isEmpty {
                let result = await AlarmController.armPlanStarts(plan)
                await ReadyPlanNotifications.schedule(plan, skipping: result.covered)
            }
        }
    }

    /// N6 / N7 at the top of the list (not under a tag filter — they have no tags): the
    /// stopwatch while it has time on it, then the "Since" counts.
    @ViewBuilder private var countUpSections: some View {
        if let watch = countUps.stopwatch, watch.isRunning || watch.elapsed() > 0 {
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    CountUpCard.stopwatch(watch, at: context.date)
                }
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { showingStopwatch = true }
                .accessibilityIdentifier("stopwatchRow")
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
        }
        if !countUps.daysSince.isEmpty {
            Section {
                ForEach(countUps.daysSince) { item in
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        CountUpCard.days(item, at: context.date)
                    }
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { openDaysSinceID = item.id }
                    .contextMenu {
                        // Asks first, as its own screen does (UI audit B18; owner, 2026-12-17).
                        Button(role: .destructive) {
                            deletingDaysSinceID = item.id
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                    .confirmationDialog(String(localized: "Delete this count?"),
                                        isPresented: Binding(get: { deletingDaysSinceID == item.id },
                                                             set: { if !$0 { deletingDaysSinceID = nil } }),
                                        titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            CountUpStore.update { $0.daysSince.removeAll { $0.id == item.id } }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
            } header: {
                Text("Counting up").glassSectionTitle()
            }
        }
    }

    /// Timers the tag filter hides: a count, tap to show everything. A finished timer
    /// still counting overtime among them gets the bell, so a ringing one isn't missed.
    private func otherTagsRow(_ hidden: [TimerPayload]) -> some View {
        let ringing = hidden.contains { $0.isFinished && $0.overtime() != nil && !TimerStore.isFinishAcknowledged(id: $0.id) }
        return Button {
            tagFilter = nil
        } label: {
            Label(String(localized: "In other tags: \(hidden.count)"), systemImage: ringing ? "bell.fill" : "line.3.horizontal.decrease.circle")
                .font(.subheadline)
                .foregroundStyle(ringing ? Sky.overtimeInk : Sky.roomInk)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("otherTagsRow")
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func renameTag(_ tag: TimerTag, to name: String) {
        TimerTagStore.update { $0.rename(tagID: tag.id, to: name) }
        organizer = TimerTagStore.load()
    }

    private func deleteTag(_ tag: TimerTag) {
        TimerTagStore.update { $0.deleteTag(id: tag.id) }
        organizer = TimerTagStore.load()
        if tagFilter == tag.id { tagFilter = nil }
    }

    /// The "Tags" submenu on a row: this phone's tags as checkmarks, plus New Tag…
    /// Outside the view-only group — a tag never changes the timer itself.
    @ViewBuilder private func tagsMenu(for payload: TimerPayload) -> some View {
        Menu {
            ForEach(organizer.tags) { tag in
                let on = (organizer.tagsByTimer[payload.id] ?? []).contains(tag.id)
                Button {
                    TimerTagStore.update { $0.toggle(tagID: tag.id, for: payload.id) }
                    organizer = TimerTagStore.load()
                } label: {
                    if on { Label(tag.name, systemImage: "checkmark") } else { Text(tag.name) }
                }
            }
            Button {
                newTagName = ""
                taggingPayload = payload
            } label: {
                Label("New Tag…", systemImage: "plus")
            }
        } label: {
            Label("Tags", systemImage: "tag")
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// iPad in a regular-width window. Not size class alone: a Pro Max iPhone in
    /// landscape is regular width too, and keeps the iPhone layout.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var isRegular: Bool { UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular }

    /// iPhone Duo open (regular × regular): every tab is its list beside the picked
    /// timer, in Apple's split arrangement.
    private var isSpread: Bool {
        DuoPosture.spreads(horizontal: horizontalSizeClass, vertical: verticalSizeClass, iPadLayout: isRegular)
    }

    /// A tap on a card picks it for a page beside the list (iPad's detail column, the
    /// Duo's right page) instead of pushing it.
    private var selectsInPlace: Bool { isRegular || isSpread }

    /// Wide enough for G13's three columns (an 11-inch iPad in landscape is 1180).
    static let wideSplitWidth: CGFloat = 1000

    /// How far toasts and the New panel sit above the bottom safe area on iPhone, to
    /// clear the system's floating tab bar.
    static let systemTabBarClearance: CGFloat = 70

    /// "+" in the bar's detached trailing circle: iOS 27's prominent role, else the
    /// search slot (iOS 26 detaches that one).
    static var newTabRole: TabRole {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        return .search
    }

    /// G13's middle column: the list the sidebar picked.
    @ViewBuilder private var regularContent: some View {
        switch selectedTab {
        case .mine, .new:
            columnContent
        case .shared:
            SharedRoomView(timers: timers, snapshot: sharedSnapshot, loaded: sharedLoaded,
                           onReview: { openPeople($0.id) },
                           onShareATimer: { showingPickToShare = true },
                           onHowInvitesWork: { showingHowInvites = true },
                           onOpen: { navigationPath = [$0] }, selectedID: navigationPath.last,
                           waiting: waitingRequests, onStopWaiting: stopWaiting)
                .navigationTitle(Text("Shared"))
        case .history:
            TimerHistoryView(showsDone: false, onRunAgain: { selectedTab = .mine; startNew($0) },
                             onOpen: { openTimerDetails($0) })
        }
    }

    /// The detail column on iPad: the selected timer, or a prompt to pick one.
    @ViewBuilder private var splitDetail: some View {
        if let timerID = navigationPath.last {
            detailDestination(timerID)
                // A fresh detail for each pick — it keeps its own @State copy.
                .id(timerID)
        } else {
            ContentUnavailableView("Choose a timer", systemImage: "timer", description: Text("Pick a timer on the left, or start a new one with +."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(GlassRoomBackground())
        }
    }

    /// The timer detail in front, if any: on iPhone Mine's or Shared's own stack,
    /// whichever tab is in front; on iPad the detail column.
    static func shownDetailID(tab: AppTab, path: [String], sharedPath: [String] = [], regular: Bool = false) -> String? {
        // iPad: the detail column shows `path.last` whichever list the sidebar picked.
        if regular { return path.last }
        switch tab {
        case .mine: return path.last
        case .shared: return sharedPath.last
        case .history, .new: return nil
        }
    }

    /// The iPhone's tab bar is on screen: not on iPad, not under a pushed detail.
    private var detailHasItsOwnStop: Bool {
        let shown = Self.shownDetailID(tab: selectedTab, path: navigationPath, sharedPath: sharedPath, regular: selectsInPlace)
        return Self.detailShowsItsOwnStop(shownID: shown, ringingIDs: Set(ringing.rings.keys),
                                          shownFinished: Self.detailIsOnItsFinish(shown, in: timers))
    }

    private var tabBarShowing: Bool {
        // The Duo's panes keep the bar beside the list.
        !isRegular && (isSpread || Self.shownDetailID(tab: selectedTab, path: navigationPath, sharedPath: sharedPath) == nil)
    }

    /// A tab root's say over the tab bar: shown at the root, the detail's call under one.
    static func rootTabBar(pathEmpty: Bool) -> Visibility { pathEmpty ? .visible : .automatic }

    @ViewBuilder private func detailDestination(_ timerID: String) -> some View {
        detailScreen(timerID)
            .toolbarVisibility(isRegular || isSpread ? .automatic : .hidden, for: .tabBar)
    }

    @ViewBuilder private func detailScreen(_ timerID: String) -> some View {
        if let payload = timers.first(where: { $0.id == timerID }) {
            TimerDetailView(payload: payload, onUpdate: applyMutation, onSequenceAdvance: { if Self.isStillStored($0.id, in: TimerStore.loadAll()) { apply($0, action: "sequenceAdvanced", rearm: $1) } }, onDelete: delete, onShare: { payload in withDisplayName { sharingPayload = payload } })
        } else {
            ContentUnavailableView("Timer unavailable", systemImage: "timer", description: Text("This timer has been deleted or has expired."))
        }
    }

    /// The list column with its title, toolbar and everything presented from it —
    /// the whole screen on iPhone, the sidebar on iPad.
    private var columnContent: some View {
            timerList
            .navigationDestination(for: String.self) { timerID in
                detailDestination(timerID)
                    // A fresh detail for each timer, as on iPad: a link replacing the
                    // path ([A] → [B], a widget tap) otherwise kept A's @State copy.
                    .id(timerID)
                    .modifier(CardZoomDestination(id: timerID, namespace: cardZoom, enabled: !isRegular && !reduceMotion))
            }
            // The tab's own name, on iPhone and in iPad's middle column (G13).
            .navigationTitle(Text("Mine"))
            .toolbar {
                // D9 · A: History on the leading side, so the trailing side keeps
                // just Settings and +.
                // iPhone: History is a tab.
                // G1: the gear alone on the left; "+" lives in the tab bar. On iPad
                // (G13) History, Settings and + are in the sidebar.
                if !isRegular {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showingSettings = true } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                        .accessibilityIdentifier("settingsButton")
                    }
                }
            }
    }

    /// G2's panel: what "+" offers on iPhone. Each choice closes the panel first.
    private var glassNewMenu: some View {
        func pick(_ action: @escaping () -> Void) -> () -> Void {
            // No spring here: the sheet rises over the panel anyway, and a presentation
            // made while it animated out dropped From Calendar's nested import sheet.
            { showingNewMenu = false; action() }
        }
        return GlassNewMenu(big: newChoices(pick), small: [
                .init(id: "Days Since…", title: "Days Since", symbol: "flag", action: pick { showingNewDaysSince = true }),
                .init(id: "Stopwatch", title: "Stopwatch", symbol: "stopwatch", action: pick { showingStopwatch = true }),
                .init(id: "From Calendar", title: "From Calendar", symbol: "calendar",
                      action: pick { openNew(.countdown, fromCalendar: true) })
            ], header: AnyView(quickEntryBar(close: { showingNewMenu = false; $0() })))
    }

    /// iPad's + popover: the same panel. A pick waits for the popover to go first: a
    /// sheet presented while another presentation closes is dropped.
    private var newPopoverPanel: some View {
        let close: (@escaping () -> Void) -> Void = { then in
            showingNewPopover = false
            showingNewToolbarPopover = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: then)
        }
        func pick(_ action: @escaping () -> Void) -> () -> Void { { close(action) } }
        return GlassNewMenu(big: newChoices(pick), small: [
                .init(id: "Days Since…", title: "Days Since", symbol: "flag", action: pick { showingNewDaysSince = true }),
                .init(id: "Stopwatch", title: "Stopwatch", symbol: "stopwatch", action: pick { showingStopwatch = true }),
                .init(id: "From Calendar", title: "From Calendar", symbol: "calendar",
                      action: pick { openNew(.countdown, fromCalendar: true) })
            ], header: AnyView(quickEntryBar(close: close)))
            .padding(.vertical, 16)
            .frame(width: 420)
            .background(GlassRoomBackground())
            .environment(\.colorScheme, .dark)
            .presentationCompactAdaptation(.popover)
            .onDisappear { quickFocused = false; quickText = "" }
    }

    /// The typing bar (1.0.18, pick B): Start makes it as typed; the preview opens New
    /// Timer filled in. `close` closes whichever panel or popover holds it, then runs
    /// what comes next.
    private func quickEntryBar(close: @escaping (@escaping () -> Void) -> Void) -> some View {
        QuickEntryBar(text: $quickText, focused: $quickFocused, onStart: { entry in
            quickFocused = false
            quickText = ""
            close { startQuick(entry) }
        }, onChange: { entry in
            quickFocused = false
            quickText = ""
            close { pendingNew = NewTimerRequest(kind: entry.isCountdown ? .countdown : .timer, fromCalendar: false, prefill: entry) }
        })
    }

    /// What the typing bar's Start makes: the sheet's Start with nothing changed (the
    /// list's tag filter applied, like the sheet's preselection).
    private func startQuick(_ entry: QuickEntry) {
        let payload = entry.payload()
        if let tagFilter {
            TimerTagStore.update { $0.setTags([tagFilter], for: payload.id) }
        }
        startNew(payload)
    }

    /// The four big things to make: the New panel's rows and the empty Mine tab's.
    private func newChoices(_ pick: (@escaping () -> Void) -> () -> Void) -> [GlassNewMenu.Item] {
        [
                .init(id: "New Timer", title: "Timer", detail: "A length: 8 min, 1 h 30 m", symbol: "timer", tint: GlassRoom.ember,
                      action: pick { openNew(.timer) }),
                .init(id: "New Countdown", title: "Countdown", detail: "To a date and time", symbol: "calendar", tint: GlassRoom.dusk,
                      action: pick { openNew(.countdown) }),
                .init(id: "New Sequence", title: "Sequence", detail: "Phases in a loop: work, break", symbol: "arrow.triangle.2.circlepath",
                      tint: GlassRoom.night, action: pick { showingNewSequence = true }),
                .init(id: "New Celebration", title: "Celebration", detail: "Counts to a moment, then celebrates", symbol: "sparkles",
                      tint: Color(red: 1, green: 0.78, blue: 0.42), action: pick { showingNewCelebration = true }),
                .init(id: "New Ready At", title: "Ready at", detail: "Things done by one time: dinner at 7:30", symbol: "flag.checkered",
                      tint: GlassRoom.mist, action: pick { showingNewPlan = true })
        ]
    }

    /// The first half of the presentations, behind `AnyView`: one modifier chain this long
    /// is a generic type nested ~60 deep, and building its metadata overflowed the
    /// iPhone's 1 MB main stack at launch (2026-12-26, two Ready at sheets added; the
    /// simulator's 8 MB stack never showed it). Keep each half well short of that.
    private func withSheets<V: View>(_ content: V) -> AnyView {
        AnyView(content
            // On the tabs, not the Mine list: + opens these from any tab, and a moment
            // can come while History or Shared is in front.
            // Every presentation carries the in-app Stop: a timer ringing without AlarmKit
            // is silenced only by it, and a sheet covered the list's banner (A6).
            .sheet(isPresented: $showingNewDaysSince) { NewDaysSinceSheet().inAppAlarmStop() }
            .sheet(isPresented: $showingNewPlan) { NewReadyPlanSheet(onCreate: makePlan).inAppAlarmStop() }
            .sheet(item: $openPlan) { request in ReadyPlanView(planID: request.id).inAppAlarmStop() }
            .onReceive(NotificationCenter.default.publisher(for: ReadyPlanStore.changed)) { _ in readyPlans = ReadyPlanStore.all() }
            .onReceive(NotificationCenter.default.publisher(for: ReadyPlanStore.openRequested)) { _ in openPendingPlan() }
            // Here, not on the iPhone tabs only: iPad's Shared column never mounts those,
            // so its Share a Timer and How invites work did nothing (audit 2026-12-19, A1).
            .sheet(isPresented: $showingHowInvites) { HowInvitesWorkSheet().inAppAlarmStop() }
            .sheet(isPresented: $showingPickToShare) {
                PickTimerToShareSheet(timers: timers.filter { !$0.isFinished && !(SharedRoom.side(of: sharedSnapshot.links[$0.id]) == .withYou) }) { payload in
                    // After the picker has gone: a sheet presented while another closes is dropped.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { withDisplayName { sharingPayload = payload } }
                }
                .inAppAlarmStop()
            }
            .fullScreenCover(isPresented: $showingStopwatch) { StopwatchView().inAppAlarmStop() }
            .fullScreenCover(isPresented: Binding(get: { openDaysSinceID != nil }, set: { if !$0 { openDaysSinceID = nil } })) {
                if let id = openDaysSinceID { DaysSinceDetail(itemID: id).inAppAlarmStop() }
            }
            .sheet(isPresented: $showingNewCelebration) { NewCelebrationSheet { startNew($0) }.inAppAlarmStop() }
            // Another moment that came meanwhile (two at the same midnight) shows next:
            // only the first one did (audit, celebrations #3).
            .fullScreenCover(item: $celebrating, onDismiss: { presentMissedCelebration() }) { payload in
                CelebrationMomentView(payload: payload, photo: TimerPhotos.image(for: payload.id),
                                      fromName: payload.celebration?.from.flatMap { $0 == DisplayNameStore.name ? nil : $0 },
                                      onNextYear: TimerStore.isReadOnly(id: payload.id) || Self.celebrationNextYear(payload) == nil
                                          ? nil : { nextYear(after: payload) },
                                      onDone: { finishCelebration(payload) },
                                      onBack: { celebrating = nil })
                // The in-app alarm sounds under the moment: its Stop must be on it too.
                .inAppAlarmStop()
            }
            .sheet(item: $pendingNew) { request in
                NewTimerSheet(initialKind: request.kind, initialTagID: tagFilter,
                              startsWithCalendarImport: request.fromCalendar, prefill: request.prefill) { payload in
                    startNew(payload)
                }
                .inAppAlarmStop()
            }
            .sheet(item: $editingPayload) { payload in
                EditTimerSheet(payload: payload, fullScreenAlarmsOff: AlarmController.fullScreenAlarmsDenied, showsTagsAndNote: true) { edited in
                    applyEdit(edited)
                }
                .inAppAlarmStop()
            }
            .confirmationDialog(String(localized: "Delete for everyone?"),
                                isPresented: Binding(get: { deleteForEveryonePayload != nil }, set: { if !$0 { deleteForEveryonePayload = nil } }),
                                titleVisibility: .visible, presenting: deleteForEveryonePayload) { payload in
                Button(String(localized: "Delete for Everyone"), role: .destructive) { delete(payload) }
            } message: { _ in
                Text("It stops for everyone you shared it with.")
            }
            .sheet(isPresented: Binding(get: { managedShare != nil }, set: { if !$0 { managedShare = nil } }), onDismiss: {
                CloudSyncController.refreshPermissions { timers = TimerStore.loadAll() }
            }) {
                if let managedShare {
                    CloudSharingView(item: managedShare.item, title: timers.first { $0.id == managedShare.timerID }?.label ?? "") {
                        CloudSyncController.didStopSharing(timerID: managedShare.timerID)
                        timers = TimerStore.loadAll()
                    }
                    .ignoresSafeArea()
                    .inAppAlarmStop()
                }
            }
            .sheet(item: $customExtendPayload) { payload in
                CustomExtendSheet { interval in
                    // The newest copy: the row's may be seconds old by now.
                    if let current = timers.first(where: { $0.id == payload.id }), !current.isFinished { extend(current, by: interval) }
                }
                .inAppAlarmStop()
            }
            .sheet(isPresented: $showingNewSequence) {
                NewSequenceSheet { payload in
                    selectedTab = .mine
                    apply(payload)
                }
                .inAppAlarmStop()
            })
    }

    /// Every sheet, alert and notification the list answered, attached above the tabs:
    /// inside a tab they'd only work while that tab is showing.
    private func withPresentations<V: View>(_ content: V) -> some View {
        withSheets(content)
            .onReceive(NotificationCenter.default.publisher(for: .quickActionTriggered)) { notification in
                // Home Screen Quick Action (long-press the app icon), warm-launch case —
                // app already running, so this subscriber exists when SceneDelegate posts.
                // Cold launch is handled separately in .onAppear (see openQuickAction).
                guard let type = notification.object as? String else { return }
                afterWhatsNewYields { openQuickAction(type) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .spotlightTimerOpened)) { notification in
                if let identifier = notification.object as? String { afterWhatsNewYields { openSpotlightTimer(identifier) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                // Each person's own midnight: a floating celebration moves to the new
                // clock and its alert with it.
                NSTimeZone.resetSystemTimeZone()
                // From the store, not the list: on a resume this can run before the list
                // reloads, and the list's older copies were saved over changes another
                // process made meanwhile (deeper audit G6). The reload that follows
                // shows them and arms whatever else changed (G1).
                let stored = TimerStore.loadAll()
                let rederived = Self.rederivedSequences(stored)
                for moved in rederived.moved {
                    let before = stored.first { $0.id == moved.id }?.advancedSequence()
                    guard TimerStore.save(moved, ifStillMatching: before) else { continue }
                    armAlerts(for: moved)
                }
                if !rederived.moved.isEmpty { WatchSyncController.pushCurrentState() }
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                // Search results carry end times written in the old zone (S6).
                TimerSpotlightIndex.shared.requestRefresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in
                // A start alarm's Start marks its plan item, then posts this.
                readyPlans = ReadyPlanStore.all()
                // Watch-relayed mutation or CloudKit silent push landed while this view
                // is already foregrounded — scenePhase alone won't fire here since we
                // never left .active. Re-read TimerStore directly.
                tellGoneShares()
                let fresh = TimerStore.loadAll()
                // A remote delete (silent push) of a timer ringing in-app must silence it,
                // as pullCloudChanges does. Before the reassign: it reads `timers`.
                let freshIDs = Set(fresh.map(\.id))
                for payload in timers where !freshIDs.contains(payload.id) {
                    stopInAppAlertIfRinging(for: payload.id, stored: nil)
                    // Removed in Messages (iPad Split View): its alarm, notifications and
                    // card stayed until the next foreground (removal audit #6).
                    tearDownIfStillGone(payload.id)
                }
                // New here from outside (a bubble's timer, Messages' Undo): armed now, as
                // the next foreground would (unfinished ones only: arming a finished one
                // cancels the alert being shown).
                let knownIDs = Set(timers.map(\.id))
                for payload in fresh where !knownIDs.contains(payload.id) && !payload.isFinished && !payload.isPending() {
                    armAlerts(for: payload)
                }
                // Changed from outside (a pause or extend in Messages beside it on iPad, a
                // copy the notification service stored): re-armed now, by the foreground's
                // own rule. Only arming new ids left AlarmKit at the old time, and the
                // next foreground compared against this reloaded list and saw no change
                // (deeper audit G1).
                let known = Dictionary(timers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for payload in fresh {
                    guard let old = known[payload.id], Self.rearmsOnOutsideChange(old: old, new: payload) else { continue }
                    armAlerts(for: payload.advancedSequence())
                }
                // A remote Repeat/Extend/Resume/Stop of a timer ringing in-app: the loop
                // is for a finish that no longer exists. Other timers' rings go on.
                for payload in fresh where !payload.isFinished {
                    stopInAppAlertIfRinging(for: payload.id, stored: payload)
                }
                for id in ringing.rings.keys { ringing.check(id, stored: fresh.first { $0.id == id }) }
                timers = fresh
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { notification in
                // Re-render so the menus' enabled state follows the new permission, and
                // re-arm just the timers whose permission changed: their full-screen
                // alert's second button depends on it (Open when view only).
                rearmAfterSharingChange(ids: notification.object as? [String] ?? [])
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.pullRequested)) { _ in
                pullCloudChanges()
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.sharingChanged)) { notification in
                // Shared or unshared (Stop Sharing / Remove Me): a timer that left a
                // view-only share needs its normal alert buttons back.
                rearmAfterSharingChange(ids: (notification.object as? String).map { [$0] } ?? [])
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.revertedToServer)) { notification in
                // CloudKit refused a change (the share became view-only): the store
                // already holds the server's copy — show it and re-arm to it.
                timers = TimerStore.loadAll()
                if let payload = notification.object as? TimerPayload { armAlerts(for: payload) }
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.changeRefused)) { notification in
                guard let payload = notification.object as? TimerPayload else { return }
                showSharingNote(String(localized: "Only the owner can change “\(payload.label)” now. Your change wasn't saved."))
            }
            .onReceive(NotificationCenter.default.publisher(for: NotificationScheduler.permissionDeniedNotification)) { _ in
                showingNotificationPermissionAlert = true
            }
            .alert("Notifications are off", isPresented: $showingNotificationPermissionAlert) {
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Timers won't alert you while the app is in the background until notifications are allowed.")
            }
            .sheet(item: $incomingPayload, onDismiss: leaveDeclinedShares) { payload in
                AddSharedTimerSheet(
                    payload: payload,
                    joinProblem: joinProblems[payload.id],
                    invite: AddSharedTimerSheet.invite(link: CloudLinkStore.get(timerID: payload.id),
                                                       ownerName: ShareInviteMemoryStore.get(payload.id).ownerName,
                                                       readOnly: TimerStore.isReadOnly(id: payload.id)),
                    onAdd: { accepted in
                        addOffered(accepted)
                        incomingPayload = nil
                    },
                    onDismiss: { incomingPayload = nil },
                    onNotNow: {
                        OfferTrace.note(payload.id, "notNow link=\(CloudLinkStore.get(timerID: payload.id) != nil) inFlight=\(acceptingOffers[payload.id, default: 0])")
                        notNowTapped.insert(payload.id)
                        _ = Self.withdrawnOffers.withLock { $0.insert(payload.id) }
                        // Not joined here yet: remembered across a kill, so the next open
                        // asks iCloud instead of offering it again.
                        if CloudLinkStore.get(timerID: payload.id) == nil { UnansweredOffers.markDeclined(payload.id) }
                        // Declined at once: an accept landing before the sheet's dismissal
                        // finishes otherwise read it as "added, then removed" and left the
                        // share even when this Apple ID was already on it.
                        declinedShareIDs.insert(payload.id)
                        incomingPayload = nil
                    }
                )
                // Owner's pick C (2026-12-20): once this link joined the share, the offer
                // closes only by Add or Not Now. A swipe only hid it, leaving the person
                // on the share (People said joined, change alerts kept coming).
                .interactiveDismissDisabled(acceptingOffers[payload.id, default: 0] > 0
                    || Self.offerNeedsAnswer(link: CloudLinkStore.get(timerID: payload.id),
                                             joinedByThisOffer: Self.offerJoined(payload.id)))
                .inAppAlarmStop()
            }
            .sheet(item: $accessRequest, onDismiss: { refreshWaitingRequests() }) { ask in
                AskToJoinSheet(request: ask.request, preview: ask.preview).inAppAlarmStop()
            }
            .onReceive(NotificationCenter.default.publisher(for: ShareInvites.openPeopleRequested)) { note in
                guard let id = note.object as? String else { return }
                openPeople(id)
            }
    }

    /// Glass Room stage 1: Mine (the list as it was), Shared, History.
    /// The system bar's selection: "+" opens (or closes) the New panel and never
    /// becomes the selected tab, so the bar's pill stays on the tab in front.
    private var sheetOpenedOutsidePanel: Bool {
        pendingNew != nil || incomingPayload != nil || accessRequest != nil || sharingPayload != nil
            || showingSettings || showingWhatsNew || celebrating != nil || showingNewSequence || showingNewCelebration
            || showingStopwatch || showingNewDaysSince || openDaysSinceID != nil || editingPayload != nil
            || showingNewPlan || openPlan != nil
    }

    private var tabSelection: Binding<AppTab> {
        Binding(get: { selectedTab }, set: { tab in
            if tab == .new {
                withAnimation(GlassMotion.panel(reduceMotion)) { showingNewMenu.toggle() }
            } else {
                if showingNewMenu { showingNewMenu = false }
                selectedTab = tab
            }
        })
    }

    /// G2: the tab's own screen blurs under the New panel, edge to edge. It sits inside
    /// the tab, so it runs under the system bar like the content does: the bar's glass
    /// keeps refracting it, × stays in reach, and there's no seam above the bar. A tap
    /// on it closes the panel.
    @ViewBuilder private var newPanelBackdrop: some View {
        if showingNewMenu && tabBarShowing {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.25))
                .ignoresSafeArea()
                .onTapGesture { withAnimation(GlassMotion.panel(reduceMotion)) { showingNewMenu = false } }
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }

    /// iPhone Duo open: the tab's list beside the picked timer, in Apple's split
    /// arrangement (meeting at the centre flat, each side clear of the fold bent).
    /// Each pane is phone-sized, so it gets compact width: a regular one would pick
    /// iPad layouts inside it.
    @ViewBuilder private func duoPages<Left: View>(@ViewBuilder left: () -> Left) -> some View {
        DuoSplit {
            left()
                .environment(\.horizontalSizeClass, .compact)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { duoListFrame = $0 }
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { duoListInsets = $0 }
                .environment(\.duoPaneInsets, duoListInsets)
        } secondary: {
            NavigationStack { splitDetail }
                .environment(\.horizontalSizeClass, .compact)
        }
    }

    private var timerTabs: some View {
        TabView(selection: tabSelection) {
            Tab("Mine", systemImage: "timer", value: AppTab.mine) {
                if isSpread {
                    duoPages {
                        NavigationStack {
                            columnContent
                                .toolbarVisibility(.visible, for: .tabBar)
                                .duoPaneSafeArea()
                        }
                    }
                    .overlay { newPanelBackdrop }
                } else {
                NavigationStack(path: $navigationPath) {
                    columnContent
                        // Shown outright at the root: the bar was seen gone on the 14 Pro
                        // after a detail closed (owner, 2026-12-18). Under a detail the root
                        // leaves it to the detail (`.hidden` there): forcing `.hidden` here
                        // too kept the bar off through a swipe back, and it popped in a
                        // second after the list was already showing (owner's recording,
                        // 2026-12-20). A plain `.visible` showed it on details.
                        .toolbarVisibility(Self.rootTabBar(pathEmpty: navigationPath.isEmpty), for: .tabBar)
                }
                .overlay { newPanelBackdrop }
                }
            }
            .accessibilityIdentifier("tab-mine")
            Tab("Shared", systemImage: "person.2", value: AppTab.shared) {
                if isSpread {
                    // As on iPad: a pick opens on the right page, not in Mine.
                    duoPages {
                        NavigationStack {
                            SharedRoomView(timers: timers, snapshot: sharedSnapshot, loaded: sharedLoaded,
                                           onReview: { openPeople($0.id) },
                                           onShareATimer: { showingPickToShare = true },
                                           onHowInvitesWork: { showingHowInvites = true },
                                           onOpen: { navigationPath = [$0] }, selectedID: navigationPath.last,
                                           waiting: waitingRequests, onStopWaiting: stopWaiting)
                                .navigationTitle(Text("Shared"))
                                .toolbar {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                                            .accessibilityLabel("Settings")
                                    }
                                }
                                .toolbarVisibility(.visible, for: .tabBar)
                                .duoPaneSafeArea()
                        }
                    }
                    .overlay { newPanelBackdrop }
                } else {
                NavigationStack(path: $sharedPath) {
                    SharedRoomView(timers: timers, snapshot: sharedSnapshot, loaded: sharedLoaded,
                                   onReview: { openPeople($0.id) },
                                   onShareATimer: { showingPickToShare = true },
                                   onHowInvitesWork: { showingHowInvites = true },
                                   zoom: reduceMotion ? nil : cardZoom,
                                   waiting: waitingRequests, onStopWaiting: stopWaiting)
                        .navigationDestination(for: String.self) { timerID in
                            detailDestination(timerID)
                                .id(timerID)
                                .modifier(CardZoomDestination(id: SharedRoom.zoomID(timerID), namespace: cardZoom, enabled: !reduceMotion))
                        }
                        .navigationTitle(Text("Shared"))
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                                    .accessibilityLabel("Settings")
                            }
                        }
                        .toolbarVisibility(Self.rootTabBar(pathEmpty: sharedPath.isEmpty), for: .tabBar)
                }
                .overlay { newPanelBackdrop }
                }
            }
            .accessibilityIdentifier("tab-shared")
            Tab("History", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                if isSpread {
                    duoPages {
                        TimerHistoryView(showsDone: false, onRunAgain: { selectedTab = .mine; startNew($0) }, onOpen: { openTimerDetails($0) },
                                         onSettings: { showingSettings = true })
                            .toolbarVisibility(.visible, for: .tabBar)
                    }
                    .overlay { newPanelBackdrop }
                } else {
                TimerHistoryView(showsDone: false, onRunAgain: { selectedTab = .mine; startNew($0) }, onOpen: { openTimerDetails($0) },
                                 onSettings: { showingSettings = true })
                    .toolbarVisibility(.visible, for: .tabBar)
                    .overlay { newPanelBackdrop }
                }
            }
            .accessibilityIdentifier("tab-history")
            // The system's detached trailing slot (Apple's own apps put Search there).
            Tab(value: AppTab.new, role: Self.newTabRole) {
                Color.clear
            } label: {
                Label(showingNewMenu ? "Close" : "New", systemImage: showingNewMenu ? "xmark" : "plus")
            }
            .accessibilityIdentifier("newButton")
        }
        // The system bar (owner, 2026-12-18, after the custom one felt laggy and had
        // no hold-and-drag): its Liquid Glass, touch-down response and drag between
        // tabs come from iOS.
        // The New panel rises from "+", just above the system bar.
        .overlay(alignment: .bottom) {
            if showingNewMenu && tabBarShowing {
                glassNewMenu
                    // Typing: just above the keyboard, which covers the tab bar.
                    .padding(.bottom, keyboardUp ? 8 : Self.systemTabBarClearance)
                    .modifier(DuoListPane(frame: isSpread ? duoListFrame : nil))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                    .accessibilityAction(.escape) { withAnimation(GlassMotion.panel(reduceMotion)) { showingNewMenu = false } }
            }
        }
        // On opening only: a pick or a detail opening closes it too, without a tap here.
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: showingNewMenu) { _, open in open }
        .onChange(of: tabBarShowing) { _, showing in if !showing { showingNewMenu = false } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        // A closed panel forgets what was typed.
        .onChange(of: showingNewMenu) { _, open in if !open { quickFocused = false; quickText = "" } }
        // Every deep link and Open sets the path: show it on Mine.
        .onChange(of: navigationPath) { _, path in
            // One detail screen per timer: the other tab's is popped. iPad shows it in
            // the detail column whatever the sidebar picked, so it stays where it is
            // (a Shared row tap sets the path too).
            if !path.isEmpty, !selectsInPlace { selectedTab = .mine; sharedPath = [] }
        }
        .onChange(of: sharedPath) { _, path in
            if !path.isEmpty { navigationPath = [] }
        }
        // iPhone Duo: folding or unfolding keeps the picked timer in front. Opened, a
        // timer pushed on Shared moves to the right page; shut, a pick made on Shared
        // or History opens in Mine, where the phone's details live.
        .onChange(of: isSpread) { _, spread in
            showingNewMenu = false
            if spread {
                if selectedTab == .shared, let picked = sharedPath.last {
                    navigationPath = [picked]
                    sharedPath = []
                }
            } else if !navigationPath.isEmpty, selectedTab != .mine {
                selectedTab = .mine
                sharedPath = []
            }
        }

    }

    private var sharedLoadKey: String {
        timers.map { "\($0.id)|\($0.updatedAt?.timeIntervalSince1970 ?? 0)" }.joined(separator: ",") + "#\(sharedReloads)"
    }

    var body: some View {
        Group {
            if isRegular {
                // D10 · A (iPad): the list as a sidebar, the selected timer's sky on the
                // right. Selection is `navigationPath.last`, so every deep link that sets
                // the path (Spotlight, widget URL, Quick Action, History's Open) selects.
                // G13: three columns — the glass sidebar (tabs, tags, Settings, +), the
                // chosen tab's list, and the selected timer's sky.
                withPresentations(
                    NavigationSplitView(columnVisibility: $columnVisibility) {
                        GlassSidebar(selection: $selectedTab, tagFilter: $tagFilter, tags: organizer.tags,
                                     mineCount: timers.count,
                                     sharedCount: SharedRoom.sections(timers, links: sharedSnapshot.links).youShare.count
                                        + SharedRoom.sections(timers, links: sharedSnapshot.links).withYou.count,
                                     tagCount: { id in timers.filter { organizer.tags(for: $0.id).contains { $0.id == id } }.count },
                                     onSettings: { showingSettings = true },
                                     onPicked: { if !wideSplit { columnVisibility = .doubleColumn } },
                                     onRename: renameTag, onDelete: deleteTag,
                                     showingNew: $showingNewPopover) { newPopoverPanel }
                            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 300)
                    } content: {
                        regularContent
                            .toolbar {
                                // Narrow: the sidebar is folded, so + and Settings stay one tap away.
                                if !wideSplit {
                                    // Same identifiers as the sidebar's, which isn't on screen then.
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                                            .accessibilityLabel("Settings")
                                            .accessibilityIdentifier("settingsButton")
                                    }
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button { showingNewToolbarPopover = true } label: {
                                            Image(systemName: "plus").accessibilityLabel("New")
                                        }
                                        .accessibilityIdentifier("newButton")
                                        .popover(isPresented: $showingNewToolbarPopover) { newPopoverPanel }
                                    }
                                }
                            }
                            .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 480)
                    } detail: {
                        NavigationStack { splitDetail }
                    }
                    .navigationSplitViewStyle(.balanced)
                    .onGeometryChange(for: Bool.self) { $0.size.width >= Self.wideSplitWidth } action: { wide in
                        wideSplit = wide
                        columnVisibility = wide ? .all : .doubleColumn
                    }
                )
            } else {
                withPresentations(timerTabs)
            }
        }
        // DEBUG `-DuoReadout`: the screen's size, size classes, hinge and layout.
        .overlay(alignment: .top) {
            if DuoPosture.showsReadout {
                DuoReadout(screen: rootSize, spread: isSpread).padding(.top, 2)
            }
        }
        .background {
            if DuoPosture.showsReadout {
                // The whole screen: a proxy's size leaves out the safe areas.
                Color.clear.ignoresSafeArea()
                    .onGeometryChange(for: CGSize.self) {
                        CGSize(width: $0.size.width + $0.safeAreaInsets.leading + $0.safeAreaInsets.trailing,
                               height: $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom)
                    } action: { rootSize = $0 }
            }
        }
        // Shared facts (links, last changes, people) for Mine's cards and the Shared tab.
        .task(id: sharedLoadKey) {
            let current = timers
            sharedSnapshot = await Task.detached(priority: .userInitiated) { SharedRoom.Snapshot.load(for: current) }.value
            sharedLoaded = true
        }
        // iPhone's New panel lives on the tabs, which aren't on screen in the regular
        // layout: a Split View resize must not bring it back open later.
        .onChange(of: isRegular) { _, _ in showingNewMenu = false }
        // A sheet opened by a Quick Action, a link or an alert: the panel stayed open
        // behind it and came back when it closed (audit A9).
        .onChange(of: sheetOpenedOutsidePanel) { _, opened in if opened { showingNewMenu = false } }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in sharedReloads += 1 }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.sharingChanged)) { _ in sharedReloads += 1 }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.revertedToServer)) { _ in sharedReloads += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in sharedReloads += 1 }
        // The 1s expiry tick, on its own, above the tabs: it must keep running with an
        // empty list, on another tab and under a pushed detail, and see every
        // zero-crossing and scheduled start (TimelineView localizes invalidation to its
        // closure, so only this clear view re-evaluates).
        .background {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Color.clear.onChange(of: context.date) { _, date in
                    checkForNewlyExpired(at: date)
                }
            }
        }
        // Outside the NavigationStack: attached to the list root, this prompt and sheet
        // never appeared while TimerDetailView was pushed, so its Share button did nothing
        // for anyone without a stored display name.
        .sheet(item: $sharingPayload) { payload in
            ShareTimerSheet(payload: payload).inAppAlarmStop()
        }
        .alert("What should we call you?", isPresented: $showingNamePrompt) {
            TextField("Your name", text: $nameInput)
            Button("Continue") {
                let trimmed = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { DisplayNameStore.name = trimmed }
                nameInput = ""
                pendingNameCompletion?()
                pendingNameCompletion = nil
            }
            Button("Skip", role: .cancel) {
                DisplayNameStore.declined = true
                pendingNameCompletion?()
                pendingNameCompletion = nil
            }
        } message: {
            Text("Shown to people you share timers with, like \"Sam paused Pasta.\" You can change it any time in Settings.")
        }
        .tint(.white)
        .overlay(alignment: .bottom) {
            // Both at once: a timer ringing within the 5 s used to replace the toast, and
            // its Undo ran out unseen.
            VStack(spacing: 0) {
                if let deleted = undoableDeletion {
                    undoToast(for: deleted)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if let label = ownerDeletedLabel {
                    ownerDeletedToast(label)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if let note = sharingNotes.first {
                    sharingNoteToast(note)
                        .id(note)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if alarm.isPlaying || vibration.isVibrating, !detailHasItsOwnStop {
                    alarmBanner
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            // Above the iPhone's tab bar (the overlay sits outside the tabs); a detail
            // screen hides the bar.
            .padding(.bottom, tabBarShowing ? Self.systemTabBarClearance : 0)
            // iPhone Duo: over the list's pane, never across the fold.
            .modifier(DuoListPane(frame: isSpread ? duoListFrame : nil))
        }
        .animation(GlassMotion.toast(reduceMotion), value: undoableDeletion?.id)
        .animation(GlassMotion.toast(reduceMotion), value: ownerDeletedLabel)
        .animation(GlassMotion.toast(reduceMotion), value: sharingNotes.first)
        .animation(GlassMotion.toast(reduceMotion), value: alarm.isPlaying || vibration.isVibrating)
        .sensoryFeedback(.impact(weight: .light), trigger: timers.count)
        .onChange(of: TimerChoiceQuery.choices(from: timers)) { _, _ in
            TimerShortcuts.updateAppShortcutParameters()
            TimerSpotlightIndex.shared.requestRefresh()
        }
        .onAppear { handleFirstAppear() }
        .task { await AlarmController.watchAuthorization { rearmAfterPermissionChange() } }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                // The Undo window ends when the app leaves the screen.
                finishUndoableDeletion()
                // No background-audio entitlement — the AVAudioPlayer loop would be cut
                // off by the OS anyway; stop it explicitly so isPlaying/the banner don't
                // linger in a stale "still ringing" state. The scheduled notification's
                // own alarm.caf sound covers the backgrounded case. `.inactive` (a
                // Control Center pull, app-switcher peek) is deliberately excluded here —
                // that's a transient gesture, not a real backgrounding, and shouldn't
                // silently kill a ringing alarm.
                ringing.stopAll(acknowledging: false)
                BackgroundRefresh.schedule()
            }
            guard newPhase == .active else { return }
            TimerSpotlightIndex.shared.requestRefresh()
            pruneTagsAndNotes()
            refreshPlans()
            // Re-read TimerStore first — a timer created while backgrounded (e.g. via
            // TimerIntents.swift's Siri intents) writes straight to the App Group and has
            // no CloudLink, so pullCloudChanges alone would never surface it here.
            let beforeBackground = Dictionary(timers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            timers = TimerStore.loadAll()
            checkPendingAccessRequests()
            tellGoneShares()
            retryFailedAccepts()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { reofferAfterAccountCheck() }
            // A request alert tapped while another sheet was up (`openPeople`).
            if let id = ShareInvites.openPeopleFor { openPeople(id) }
            // Same sequence re-derivation as onAppear, and for the same reason: must
            // run before reconcileRepeat, since a mid-sequence payload sitting
            // un-advanced also reads as `isFinished`.
            let rederived = Self.rederivedSequences(timers)
            timers = rederived.timers
            for advanced in rederived.moved {
                TimerStore.save(advanced)
                armAlerts(for: advanced)
            }
            // Fold any "Repeat" tapped on a fired timer's AlarmKit panel back into the
            // local model, then re-arm ONLY those so the alarm and our copy agree on the
            // endDate — leave every other timer's alarm / Live Activity untouched.
            let revivedIDs = AlarmController.reconcileRepeat(into: &timers)
            if !revivedIDs.isEmpty {
                for id in revivedIDs {
                    if let revived = timers.first(where: { $0.id == id }) {
                        TimerStore.save(revived)
                        armAlerts(for: revived)
                        CloudSyncController.pushUp(revived, action: "repeated")
                    }
                }
                WatchSyncController.pushCurrentState()
            }
            for payload in timers where payload.recurrence != nil { armAlerts(for: payload) }
            // Full-screen alarms allowed or turned off in Settings meanwhile.
            if AlarmController.authorizationChangedSinceLastCheck() { rearmAfterPermissionChange() }
            // A change made while backgrounded by something that can't move AlarmKit (an
            // extend/pause in Messages, a timer composed there) left AlarmKit at its old
            // time or unarmed. Re-arm only new or changed payloads that aren't finished — re-arming an unchanged or
            // ringing one would cancel the alert the person is opening the app from.
            for payload in timers where payload.recurrence == nil && payload.sequence == nil && !payload.isExpired {
                if let old = beforeBackground[payload.id], Self.alertShape(old) == Self.alertShape(payload) { continue }
                armAlerts(for: payload)
            }
            // Same for a sequence paused, extended or cancelled in Messages (or saved by the
            // notification service): its pre-armed phase alarms kept the old times. Compared
            // at the same projection; finished ones too, so a cancel tears the window down
            // (the sequence path never cancels an occurrence that is ringing).
            for payload in timers where Self.sequenceNeedsRearm(before: beforeBackground[payload.id], now: payload) {
                armAlerts(for: payload)
            }
            // A scheduled quiet sequence that has come within the card's window since it was
            // armed (N8 requests it only then; alerts F8). `start` reuses a card already
            // waiting, so this only fills the gap.
            for payload in Self.needingScheduledCard(timers, usesCustomCard: AlarmController.usesCustomCard(for:)) {
                LiveActivityController.start(for: payload)
            }
            // An open TimerDetailView holds its own copy; without this it kept showing
            // (and on Pause/+1:00, saving and pushing) the pre-background state.
            NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
            // Runs that ended while the app was away (TimerHistory.swift).
            TimerHistory.scan()
            // Not over a deep link's screen at launch (this runs then too): onAppear
            // already left it out (audit, celebrations #5).
            if !(deepLinkArrived && Date().timeIntervalSince(appearedAt) < 5) { presentMissedCelebration() }
            // A timer deleted in Messages while the app was away leaves its alarm behind.
            AlarmController.sweepStrayAlarms()
            pullCloudChanges()
            // The owner can switch a share to view only at any time; re-read so the
            // controls match before anyone taps one.
            CloudSyncController.refreshPermissions {
                timers = TimerStore.loadAll()
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
            }
            // Opportunistic Live Activity keep-alive: there's no server here to push a
            // periodic refresh while the app isn't running, so a multi-day countdown's
            // activity only survives past iOS's ~8h no-update budget if something re-pushes
            // it — foregrounding the app is the cheapest reliable trigger available.
            // The custom Live Activity only runs where AlarmKit doesn't own one —
            // both toggles off, for either kind (see armAlerts).
            LiveActivityController.refreshAll(from: timers.filter { AlarmController.usesCustomCard(for: $0) })
            LiveActivityController.endFinished(timers.filter { AlarmController.usesCustomCard(for: $0) })
        }
        .onOpenURL { url in
            afterWhatsNewYields {
                if let timerID = TimerAppLink.timerID(from: url) {
                    // Settings' test alarm card links to an id no timer has: just open
                    // the app, not the "timer unavailable" screen.
                    guard timerID != AlarmController.testAlarmTimerID else { return }
                    openTimerDetails(timerID)
                } else {
                    handleIncoming(url: url)
                }
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                afterWhatsNewYields { openSpotlightTimer(identifier) }
            }
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            afterWhatsNewYields { handleIncoming(url: activity.webpageURL) }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView().inAppAlarmStop()
        }
        .fullScreenCover(isPresented: $showingWhatsNew, onDismiss: { if !deepLinkArrived { presentMissedCelebration() } }) {
            WhatsNewView { showingWhatsNew = false }.inAppAlarmStop()
        }
    }

    /// A deep link beats the What's New tour: suppress it if it hasn't appeared yet, or
    /// dismiss it first — presenting a sheet while the cover is still up (or on its way
    /// down) silently drops the sheet.
    private func afterWhatsNewYields(_ action: @escaping () -> Void) {
        deepLinkArrived = true
        lastLinkAt = Date()
        guard showingWhatsNew else { return action() }
        showingWhatsNew = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: action)
    }

    /// The list's first appearance (moved out of `.onAppear`: inside the long modifier
    /// chain, Xcode 26.6 gave up type-checking `body`).
    private func handleFirstAppear() {
        // Once per launch: on iPad a regular ↔ compact resize (Split View, Stage
        // Manager) swaps the Group's child and ran it all again — re-arm, sweep, pull
        // (UI audit B10). The move to the front still runs its own reload.
        guard !launchRoutineRan else { return }
        launchRoutineRan = true
        checkPendingAccessRequests()
        tellGoneShares()
        if let id = ShareInvites.openPeopleFor { openPeople(id) }
        openPendingPlan()
        TimerShortcuts.updateAppShortcutParameters()
        TimerSpotlightIndex.shared.requestRefresh()
        timers = TimerStore.loadAll()
        // Re-derive every sequence's current phase from scratch before anything
        // else touches `timers` — correct no matter how long the app was closed
        // (even having missed several whole phases), and must run before
        // reconcileRepeat so a legitimately mid-sequence payload never reaches it
        // still reading as merely "finished" (see AlarmController.reconcileRepeat).
        let rederived = Self.rederivedSequences(timers)
        timers = rederived.timers
        for advanced in rederived.moved { TimerStore.save(advanced) }
        // Fold any "Repeat" tapped on a fired timer's AlarmKit panel back in before
        // arming — the arm loop below then re-aligns the alarm to the revived endDate.
        for id in AlarmController.reconcileRepeat(into: &timers) {
            if let revived = timers.first(where: { $0.id == id }) {
                TimerStore.save(revived)
                // Other participants of a shared timer never saw this Repeat before.
                CloudSyncController.pushUp(revived, action: "repeated")
            }
        }
        // Finished sequences too: one cancelled elsewhere (Messages, the notification
        // service) still has pre-armed phase alarms; re-arming a finished sequence only
        // cancels those, never an occurrence that is ringing.
        for payload in timers where !payload.isExpired || payload.sequence != nil {
            armAlerts(for: payload)
        }
        // Every timer was just armed for the current permission: remember it.
        _ = AlarmController.authorizationChangedSinceLastCheck()
        // After arming: cancels AlarmKit alarms no stored timer explains (e.g. a paused
        // one left by a timer deleted in Messages, which can't reach AlarmKit).
        AlarmController.sweepStrayAlarms()
        LiveActivityController.endFinished(timers.filter { AlarmController.usesCustomCard(for: $0) })
        SharePlayController.shared.onReceive = { receiveFromSharePlay($0) }
        RecentTimersStore.seedIfNeeded(from: timers)
        RecentTimersSync.refresh()
        pullCloudChanges()
        retryFailedAccepts()
        // After the launch's own link (and the tour's 0.6 s beat) had their turn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { reofferAfterAccountCheck() }
        if SceneDelegate.pendingSpotlightIdentifier != nil || SceneDelegate.pendingShortcutType != nil {
            deepLinkArrived = true
        }
        // The tour is set 0.6 s later, so `showingWhatsNew` was always false here: a
        // missed moment covered first, dropped the tour, and the tour was marked seen.
        // With a tour coming, the moment waits until it closes.
        let touring = presentWhatsNewIfNeeded()
        if !touring && !deepLinkArrived { presentMissedCelebration() }
        if let identifier = SceneDelegate.pendingSpotlightIdentifier {
            SceneDelegate.pendingSpotlightIdentifier = nil
            openSpotlightTimer(identifier)
        }
        // Cold-launch Quick Action: SceneDelegate's willConnectTo runs before this
        // .onAppear (and before .onReceive's subscriber exists), so it buffers the
        // shortcut type in a static var instead of posting — drain it here.
        if let type = SceneDelegate.pendingShortcutType {
            SceneDelegate.pendingShortcutType = nil
            openQuickAction(type)
        }
    }

    /// An Apple ID switched while Timer was closed: the old account's links and offers go
    /// at the first account check, so an offer isn't shown (or accepted) before it
    /// (audit 2026-12-20 #8). Bounded like pulls: at most 10 s.
    private func reofferAfterAccountCheck() {
        CloudSyncController.whenAccountChecked { DispatchQueue.main.async { reofferUnansweredJoin() } }
    }

    /// Owner's pick 1 (2026-12-20): an invite whose Add sheet Timer went away from
    /// unanswered is offered again, one at a time, at launch and on each return to the
    /// foreground. Never over something on screen, the tour, or a link that just came:
    /// it waits for the next chance. Stored isn't answered (a pull may have stored the
    /// joined timer behind the sheet); Add, Not Now, Ask to Join, a gone share, or an
    /// explicit open elsewhere (a Messages bubble, the link again) settle it.
    private func reofferUnansweredJoin() {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        #endif
        guard scenePhase == .active, incomingPayload == nil, accessRequest == nil, waitingOpen == nil,
              !whatsNewWaiting, !showingWhatsNew, !presentsSomething(),
              lastLinkAt.map({ Date().timeIntervalSince($0) > 3 }) ?? true else { return }
        let stored = TimerStore.loadAll()
        for (id, entry) in UnansweredOffers.all().sorted(by: { $0.value.at > $1.value.at }) {
            guard acceptingOffers[id, default: 0] == 0 else { continue }
            let decision = UnansweredOffers.reoffer(entry, link: CloudLinkStore.get(timerID: id))
            guard decision != .drop, let url = URL(string: entry.url), let parsed = TimerPayload.from(url: url),
                  parsed.id == id else {
                UnansweredOffers.remove(id)
                continue
            }
            if decision == .checkDeclined {
                checkDeclinedOffer(id, url: url)
                continue
            }
            guard decision == .offerJoined, let copy = stored.first(where: { $0.id == id }) else {
                // Not linked, or linked but not here: offered as the link would be; its
                // accept refreshes the copy and settles the joined mark.
                handleIncoming(url: url)
                return
            }
            // Linked and stored by a pull meanwhile: shown as it is (no accept to run).
            // Joined by this offer only if the account wasn't on the share when it asked.
            if entry.wasMember == false { UnansweredOffers.markJoined(id) }
            declinedShareIDs.remove(id)
            notNowTapped.remove(id)
            hiddenOffers.remove(id)
            joinProblems[id] = nil
            incomingPayload = copy.advancedSequence()
            lastOfferedShareID = id
            return
        }
    }

    /// Live links that couldn't join (offline) for a timer added as a copy: try them again
    /// (handleIncoming on a stored timer shows nothing and upgrades it once joined).
    private func retryFailedAccepts() {
        for (id, url) in CloudLinkStore.acceptRetries() {
            #if DEBUG
            // A UI test's seeded Joining copy has no real share to try.
            if id.hasPrefix("joining-seed") { continue }
            #endif
            guard CloudLinkStore.get(timerID: id) == nil, timers.contains(where: { $0.id == id }) else {
                setAcceptRetry(id, link: nil)
                continue
            }
            guard !CloudLinkStore.isAcceptInFlight(timerID: id), acceptingOffers[id] == nil else { continue }
            handleIncoming(url: url)
        }
    }

    /// Cold launch only (onAppear). Waits a beat so a link delivered right after
    /// launch can claim the screen first; the version is marked seen either way.
    /// True when the tour is about to show.
    @discardableResult
    private func presentWhatsNewIfNeeded() -> Bool {
        guard WhatsNew.consumeLaunchPresentation() else { return false }
        whatsNewWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            whatsNewWaiting = false
            if !deepLinkArrived { showingWhatsNew = true } else { presentMissedCelebration() }
        }
        return true
    }

    private func openSpotlightTimer(_ identifier: String) {
        guard let timerID = TimerSpotlightIndex.timerID(from: identifier) else { return }
        openTimerDetails(timerID)
    }

    private func openTimerDetails(_ timerID: String) {
        timers = TimerStore.loadAll()
        // Show the unavailable destination for a stale deleted result; never import
        // or recreate a timer from search metadata.
        navigationPath = [timerID]
        // iPad shows it in the detail column beside whatever the sidebar has (History's
        // Open keeps History, owner's pick A8 B); iPhone's detail lives in Mine.
        if !selectsInPlace { selectedTab = .mine }
        TimerSpotlightIndex.shared.requestRefresh()
    }

    /// The empty room: the same four choices as the New panel, on glass (owner,
    /// 2026-12-18), plus one-tap starts — Recent timers, or a few presets on a fresh
    /// install.
    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Start something")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.bottom, 4)
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        ForEach(newChoices { $0 }) { item in
                            GlassChoiceRow(item: item, identifier: "empty-" + item.id)
                        }
                    }
                }

                let recents = RecentTimersStore.all()
                Text(recents.isEmpty ? "Quick start" : "Recent")
                    .skyLabel(11)
                    .foregroundStyle(Sky.roomInk)
                    .padding(.top, 10)
                GlassEffectContainer(spacing: 8) {
                ChipFlowLayout(spacing: 8) {
                    if recents.isEmpty {
                        ForEach([3.0, 5, 10, 25], id: \.self) { minutes in
                            emptyStateChip(Text("\(Int(minutes)) min"), symbol: nil) {
                                startNew(TimerPayload.compose(label: "", kind: .timer, minutes: minutes, targetDate: Date()))
                            }
                        }
                    } else {
                        ForEach(recents) { recent in
                            emptyStateChip(Text(recent.title), symbol: recent.isSequence ? recent.symbolName : nil) {
                                startNew(recent.payload(), fromRecent: recent)
                                RecentTimersStore.record(recent)
                                RecentTimersSync.refresh()
                            }
                        }
                    }
                }
                }
                Text("Timers shared with you in Messages show up here too.")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(GlassRoomBackground())
    }

    private func emptyStateChip(_ title: Text, symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).imageScale(.small) }
                title
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(.white)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Starts right away")
    }

    /// Bar shown while the foreground alarm loop (AlarmPlayer) is sounding —
    /// same "Time is up" role the native Clock app's Stop button plays.
    /// The finished timer's own detail screen is on top and has its own Stop: the banner
    /// there was a second Stop that could cover Repeat or Delete (UI audit B11; owner,
    /// 2026-12-17). Only when that timer is the one ringing: with another finished timer
    /// still unacknowledged, the banner (which stops them all) stays.
    /// Read from the rings (cross-check): a detail screen shows Stop only for its own
    /// ring, so another timer ringing keeps the banner.
    /// And only while that screen is on its finish (it has no Stop otherwise): a
    /// sequence or repeating countdown has moved on to its next phase or occurrence
    /// while it rings, and the banner is then the only Stop (re-audit, HIGH).
    static func detailShowsItsOwnStop(shownID: String?, ringingIDs: Set<String>, shownFinished: Bool) -> Bool {
        guard let shownID, shownFinished else { return false }
        return ringingIDs == [shownID]
    }

    /// Whether the detail screen for `id` is on its finish (its Stop / Done), read as
    /// that screen reads it: the copy brought up to date, a yearly one never.
    static func detailIsOnItsFinish(_ id: String?, in timers: [TimerPayload], at date: Date = Date()) -> Bool {
        guard let stored = timers.first(where: { $0.id == id }), stored.recurrence == nil else { return false }
        let shown = stored.advancedSequence(at: date)
        return !shown.isPaused && shown.endDate <= date
    }

    /// G1: an ember banner, "Tea · Time's up", with a dark Stop. It stays at the bottom
    /// (not under the tags as drawn) so it shows on every tab.
    private var alarmBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.fill").accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let ringing = self.ringing.newest ?? ringingTimer
                let over = ringing.flatMap { Sky.overtimeText(for: $0, at: context.date, acknowledged: false) }
                Text([ringing?.label, [String(localized: "Time's up"), over].compactMap { $0 }.joined(separator: " ")]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                // The banner covers every timer that's ringing: each ring is stopped and
                // acknowledged, and every finished one recorded too (as before).
                ringing.stopAll(acknowledging: true)
                for payload in timers where payload.isExpired {
                    TimerStore.acknowledgeFinish(id: payload.id)
                }
            } label: {
                Text("Stop")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 1, green: 0.89, blue: 0.81))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .background(Capsule().fill(GlassRoom.emberInk))  // solid on the glass banner
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(GlassRoom.emberInk)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(GlassRoom.ember.opacity(0.9)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    /// A celebration that reached zero while the app was away, within the hour and not
    /// yet seen: its moment, once.
    private func presentMissedCelebration() {
        // Never over the tour, nor in its 0.6 s wait: the launch's move to the front ran
        // this too, and the moment's cover dropped a tour already marked seen (K7). The
        // tour's dismissal shows the moment.
        guard !whatsNewWaiting, !showingWhatsNew else { return }
        guard let missed = Self.missedCelebration(in: timers, at: Date()) else { return }
        showCelebration(missed)
    }

    /// A cover can't present over a sheet (it's dropped, never retried), so a moment
    /// that comes while one is open waits for it to close.
    private func showCelebration(_ moment: TimerPayload) {
        guard celebrating == nil, celebrationWait == nil else { return }
        guard presentsSomething() else { celebrating = moment; return }
        celebrationWait = Task { @MainActor in
            while !Task.isCancelled, presentsSomething() {
                try? await Task.sleep(for: .milliseconds(400))
            }
            celebrationWait = nil
            // Deleting clears the acknowledgment, so check it's still here too. A sheet
            // left open overnight showed the moment the next morning: only within the
            // hour, and not if seen meanwhile (audit, celebrations #4).
            guard !Task.isCancelled, celebrating == nil,
                  TimerStore.loadAll().contains(where: { $0.id == moment.id }),
                  // Not "unless Stopped": AlarmKit's Stop on the alert, tapped while a
                  // sheet held the moment back, silenced the alarm and lost the moment
                  // nobody saw (deeper audit R5). Seen is what counts; a Stop made on
                  // another phone is marked seen when it's stored (R1).
                  Self.momentStillDue(moment, at: Date()) else {
                presentMissedCelebration()
                return
            }
            celebrating = moment
        }
    }

    /// A moment that waited (for a sheet to close) is still shown: within the hour of its
    /// end and not shown here meanwhile. Pure but for the seen list.
    static func momentStillDue(_ moment: TimerPayload, at date: Date) -> Bool {
        TimerStore.celebrationMomentStillDue(moment, at: date)
    }

    /// A one-off or repeating celebration whose moment came within the hour while the
    /// app was away, not yet shown here (yearly ones too since 1.0.16, owner's pick).
    static func missedCelebration(in timers: [TimerPayload], at date: Date, timeZone: TimeZone = .current) -> TimerPayload? {
        timers.compactMap { TimerStore.unseenCelebrationMoment($0, at: date, timeZone: timeZone) }
            .max { $0.endDate < $1.endDate }
    }

    /// Done (or Next year) on a celebration's moment: the finish is seen. A yearly one
    /// has already moved to next year, whose finish must still alert, so only a copy
    /// that is still finished is acknowledged.
    private func finishCelebration(_ payload: TimerPayload) {
        celebrating = nil
        // Done is the moment's Stop, as in Messages and the Clip: the in-app loop kept
        // ringing after it (audit, celebrations #1). A ringing alert of this timer goes
        // too, a repeating one's included (its copy has moved on already).
        // Only when this timer is the one sounding: the detail screen starts the loop
        // without naming it, and Done then silenced another timer's alarm unstopped.
        ringing.release(payload.id)
        let id = payload.id
        guard TimerStore.loadAll().first(where: { $0.id == payload.id })?.isExpired ?? false else {
            Task { await AlarmController.dismissRinging(timerID: id, reason: "done") }
            return
        }
        TimerStore.acknowledgeFinish(id: payload.id)
        LiveActivityController.end(id: payload.id)
        Task { await AlarmController.dismissRinging(timerID: id, reason: "done") }
    }

    /// "Next year" on a one-off celebration's moment: the same wall-clock time a year
    /// later, with a year in the message moved on too ("Happy New Year 2027!" → 2028).
    /// nil for a repeating one (it already counts to its next occurrence). Gregorian,
    /// like the presets, whatever calendar the phone shows: a year on in Umm al-Qura
    /// landed 11 days early and left "2027" in the message.
    static func celebrationNextYear(_ payload: TimerPayload, at date: Date = Date(), timeZone: TimeZone = .current) -> TimerPayload? {
        let shown = payload.projectedCelebration(in: timeZone)
        // Read on the celebration's own clock (a floating one's is this clock after the
        // projection): a fixed one made in Tokyo for 1 Jan, read in New York, is 31 Dec
        // there, and its next year is Tokyo's next 1 Jan.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shown.celebration?.zone.flatMap(TimeZone.init(identifier:)) ?? timeZone
        guard var celebration = shown.celebration, shown.recurrence == nil, shown.sequence == nil,
              let target = Self.nextYearTarget(after: shown.endDate, anchorMonth: celebration.anchorMonth,
                                               anchorDay: celebration.anchorDay, calendar: calendar),
              target > date else { return nil }
        var next = shown.edited(label: shown.label, alarmEnabled: shown.alarmEnabled, vibrationEnabled: shown.vibrationEnabled,
                                targetDate: target, at: date, timeZone: timeZone)
        let year = String(calendar.component(.year, from: shown.endDate))
        let nextYear = String(calendar.component(.year, from: target))
        celebration.message = celebration.message.replacingOccurrences(of: year, with: nextYear)
        // `edited` moved a floating one's zone to this clock with its new target.
        celebration.zone = next.celebration?.zone ?? celebration.zone
        next.celebration = celebration
        return next
    }

    /// A year on from `end` on `calendar` (the celebration's own clock). The anchor only
    /// undoes a clamp: a year on from a common year's 28 Feb, set for the 29th, is 29 Feb
    /// when that year has one. An end moved off its day (extended past midnight) keeps
    /// the plain year. Pure.
    static func nextYearTarget(after end: Date, anchorMonth: Int?, anchorDay: Int?, calendar: Calendar) -> Date? {
        guard let plain = calendar.date(byAdding: .year, value: 1, to: end) else { return nil }
        guard let anchorMonth, let anchorDay else { return plain }
        let parts = calendar.dateComponents([.month, .day], from: plain)
        guard parts.month == anchorMonth, let day = parts.day, day < anchorDay,
              let length = calendar.range(of: .day, in: .month, for: plain)?.count, length >= anchorDay,
              calendar.dateComponents([.month, .day], from: end).day.map({ $0 == day }) == true else { return plain }
        return calendar.date(byAdding: .day, value: anchorDay - day, to: plain)
    }

    /// Next year on the moment: from the newest stored copy (a rename or toggle pulled
    /// in while the moment showed is kept), through `applyMutation`'s checks (view-only,
    /// deleted meanwhile, an alert still ringing). On a shared floating celebration it
    /// stays on this phone (`CloudSyncController.staysOnThisPhone`).
    private func nextYear(after moment: TimerPayload) {
        finishCelebration(moment)
        guard let latest = TimerStore.loadAll().first(where: { $0.id == moment.id }),
              let next = Self.celebrationNextYear(latest) else { return }
        applyMutation(next, action: "nextYear")
    }

    /// The timer that's ringing, for the banner: the latest finished one not stopped.
    private var ringingTimer: TimerPayload? {
        timers.filter { $0.isExpired && $0.overtime() != nil && !TimerStore.isFinishAcknowledged(id: $0.id) }
            .max { $0.endDate < $1.endDate }
    }

    /// Fires the foreground alarm loop the moment a timer this screen has actually
    /// watched running (in `armedIDs`) transitions to expired. Only membership in
    /// `armedIDs` — never "loaded already expired" — counts as a zero-crossing, so
    /// a stale finished timer (loaded on launch, or arriving already-done via
    /// CloudKit) can't trigger the alarm. Paused timers are never expired, so they
    /// stay armed and alarm correctly once resumed and run down.
    private func checkForNewlyExpired(at date: Date) {
        // A pending payload's real alert is already armed from creation regardless --
        // AlarmKit's own `schedule: .fixed(endDate)` transitions scheduled->countdown
        // on its own at the real start time (see AlarmController.scheduleAlarm), and a
        // both-toggles-off payload's NotificationScheduler alert was already set for
        // `endDate` too. Calling the full `armAlerts` here would cancel-then-reschedule
        // the AlarmKit alarm at exactly the moment it's transitioning on its own --
        // the exact cancel-out-from-under-the-user race CLAUDE.md already warns about
        // elsewhere (see `alarmKitOwnsAlert`). Only the custom Live Activity (the
        // both-toggles-off case only) actually needs a nudge here: it's deliberately
        // withheld while pending, and without this it would only appear on the next
        // background/foreground cycle.
        let justStarted = timers.filter { pendingIDs.contains($0.id) && !$0.isPending(at: date) }
        if !justStarted.isEmpty {
            TimerSpotlightIndex.shared.requestRefresh()
            // The Watch leaves pending sequences out; it showed nothing until the next
            // change (audit C6).
            WatchSyncController.pushCurrentState()
        }
        // Assigned only on change: these drive the list's re-evaluation now that it has
        // no TimelineView of its own.
        let nowPending = Set(timers.filter { $0.isPending(at: date) }.map(\.id))
        if nowPending != pendingIDs { pendingIDs = nowPending }
        for payload in justStarted where AlarmController.usesCustomCard(for: payload) {
            LiveActivityController.start(for: payload)
        }

        // The full-screen alarm was dismissed (its Stop never reaches the app): end the
        // "+10:00" count as the in-app Stop would. Lists, detail, Messages and the Clip
        // all read the same acknowledgment.
        for id in AlarmController.dismissedFinishes(timers, at: date) {
            TimerStore.acknowledgeFinish(id: id)
        }
        // A Stop that doesn't re-arm (Done, the banner, Messages) must still drop the
        // backup alarm of a finish the TV was sounding.
        AlarmController.dropStoppedTVBackups(timers, at: date)

        let stillRunning = Set(timers.filter { !$0.isExpired }.map(\.id))
        let justFinished = armedIDs.subtracting(stillRunning)
        if stillRunning != armedIDs { armedIDs = stillRunning }
        guard !justFinished.isEmpty else { return }
        // A payload AlarmKit is handling (alarm on + authorized) gets AlarmKit's own
        // full-screen alert, even in the foreground — running the in-app AVAudioPlayer
        // loop + banner on top of it would double the sound. Only sound the in-app loop
        // where the app itself is the alarm: alarm off, or alarm on with AlarmKit
        // permission denied. A payload AlarmKit handled — even one already stopped
        // from its panel — must not re-bang on app open (shouldSoundInAppAlarm/
        // shouldVibrateInApp key on auth state, not alarm-dismissed state, for exactly
        // this reason).
        // The list's copy can lag the store (a pause from the Lock Screen, Messages or a
        // pull not reloaded yet): it rang at the old end, and the advance below saved
        // the old run back over the newer change (deeper audit R6; Messages checks the
        // same). A newer stored copy is shown instead; a deleted one is left alone.
        let store = TimerStore.loadAll()
        var finished: [TimerPayload] = []
        for payload in timers where justFinished.contains(payload.id) {
            guard let stored = store.first(where: { $0.id == payload.id }) else { continue }
            if TimerStore.runMovedElsewhere(shown: payload, stored: stored, at: date) {
                let current = stored.advancedSequence(at: date)
                if let index = timers.firstIndex(where: { $0.id == payload.id }) { timers[index] = current }
                if !current.isExpired { armedIDs.insert(current.id) }
                continue
            }
            finished.append(payload)
        }
        guard !finished.isEmpty else { return }
        // A celebration's moment: before anything advances a yearly one to next year.
        // Within the hour only: after the app was suspended, the first tick saw a run
        // that ended hours ago as just finished (deeper audit R3; the owner's K3 hour).
        if let moment = finished.first(where: { $0.celebration != nil && !TimerStore.isFinishAcknowledged(id: $0.id)
                                                && !TimerStore.isCelebrationSeen(id: $0.id, end: $0.endDate)
                                                && date.timeIntervalSince($0.endDate) < TimerPayload.overtimeLimit }) {
            showCelebration(moment)
        }
        // Plain timers only: a sequence's custom Live Activity carries on into the next
        // phase (armAlerts below updates it in place). Exhausted sequences are ended on
        // the next launch/foreground pass.
        // Repeating countdowns too: they move to their next occurrence below, and ending
        // the card here raced that update (the end ran first; no card until foreground).
        LiveActivityController.endFinished(finished.filter { $0.sequence == nil && $0.recurrence == nil && AlarmController.usesCustomCard(for: $0) })
        for payload in finished.sorted(by: { $0.endDate < $1.endDate }) { ringing.start(payload) }
        // Sequence payloads: this 1s tick is the only hook that sees a live
        // zero-crossing while the app stays foregrounded — onAppear/scenePhase only
        // fire at launch/backgrounding. Alerts above already fired off the
        // pre-advance (just-ended) phase; advance now, after, so the next phase's own
        // zero-crossing is still detected on a later tick (re-adds its id to
        // `armedIDs` unless the whole sequence just ran out).
        // While AlarmKit itself is presenting this payload's alert, advance and persist
        // but don't re-arm: the following phases are already pre-armed (see
        // AlarmController.performSequenceReschedule) at exactly the dates
        // `advancedSequence` derives, and touching AlarmKit from this tick is what used
        // to cancel the just-presented alert out from under the user (confirmed on
        // device, back when every phase shared one alarm id).
        for payload in finished where payload.sequence != nil || payload.recurrence != nil {
            let advanced = payload.advancedSequence(at: date)
            // …unless the pre-armed window ran out (a sequence longer than it).
            let rearm = payload.recurrence != nil || !AlarmController.alarmKitOwnsAlert(for: payload)
                || AlarmController.sequenceWindowRanOut(for: advanced)
            #if DEBUG
            AlarmController.logAlertButton("tick-advance timer=\(payload.id.prefix(8)) to=\(advanced.sequenceGlobalIndex ?? -1) rearm=\(rearm)")
            #endif
            apply(advanced, action: "sequenceAdvanced", rearm: rearm)
            if !advanced.isExpired {
                armedIDs.insert(advanced.id)
            }
        }
    }

    /// The card plus how it opens: on iPhone a hidden NavigationLink behind it (a
    /// visible one draws the gray chevron outside the sky); on iPad a tap that selects
    /// it for the detail column, outlined while shown. Separate branches on purpose —
    /// a tap gesture installed on iPhone rows too (even with a gated body) can take the
    /// tap away from the NavigationLink.
    @ViewBuilder private func selectableCard(_ payload: TimerPayload) -> some View {
        let card = LiveGlassCard(payload: payload, tags: organizer.tags(for: payload.id).map(\.name),
                                 shared: SharedRoom.side(of: sharedSnapshot.links[payload.id]) != nil,
                                 change: SharedRoom.lastChange(sharedSnapshot.facts[payload.id], stored: payload))
            // C9 · A: landscape (and iPad) cards stop at 560 pt, centered.
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        if selectsInPlace {
            card
                .contentShape(Rectangle())
                .onTapGesture { navigationPath = [payload.id] }
                // VoiceOver hears which timer the detail column shows, not just sighted users.
                .accessibilityAddTraits(navigationPath.last == payload.id ? .isSelected : [])
                .overlay {
                    if navigationPath.last == payload.id {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                            .frame(maxWidth: 560)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            card
                .matchedTransitionSource(id: payload.id, in: cardZoom) { $0.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)) }
                .background(NavigationLink("", value: payload.id).opacity(0))
        }
    }

    private func row(for payload: TimerPayload) -> some View {
        selectableCard(payload)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        // No full swipe: removing a timer shared with you can't be redone from here.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                requestDelete(payload)
            } label: {
                Label(removalTitle(for: payload), systemImage: "trash")
            }
            // Explicit tint: with a clear listRowBackground the destructive role's
            // default red fill drops out and the button reveals as a white slab.
            .tint(.red)
        }
        // No full swipe: a long right swipe paused a shared timer for everyone (UI audit
        // B9; owner, 2026-12-17). Pause stays one tap away.
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            // A view-only share offers no changes — only Delete (remove from this phone).
            if TimerStore.isReadOnly(id: payload.id) {
                EmptyView()
            } else if payload.isFinished {
                Button {
                    repeatTimer(payload)
                } label: {
                    Label("Repeat", systemImage: "arrow.clockwise")
                }
                .tint(.indigo)
            } else if payload.isPending() {
                // Pause/Extend don't mean anything before a scheduled start actually
                // begins -- Delete (already the trailing swipe action) doubles as
                // "Cancel", and this lets someone not wait for the pick they made.
                Button {
                    startEarly(payload)
                } label: {
                    Label("Start Now", systemImage: "play.fill")
                }
                .tint(.teal)
            } else {
                Button {
                    togglePause(payload)
                } label: {
                    Label(payload.isPaused ? "Resume" : "Pause",
                          systemImage: payload.isPaused ? "play.fill" : "pause.fill")
                }
                .tint(.teal)

                Button {
                    extend(payload, by: 60)
                } label: {
                    Label("+1 min", systemImage: "plus")
                }
                .tint(.indigo)
            }
        }
        .contextMenu {
            if payload.sequence.map(TimerSequenceWire.isValid) ?? true {
                Button {
                    withDisplayName { sharingPayload = payload }
                } label: {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
            }
            if CloudLinkStore.get(timerID: payload.id)?.isShared == true {
                Button {
                    // The owner manages people in the share sheet (each with their own
                    // rights); Apple's screen would offer "anyone with the link".
                    if CloudLinkStore.get(timerID: payload.id)?.isOwner == true { sharingPayload = payload } else { manageSharing(payload) }
                } label: {
                    Label("Manage Sharing", systemImage: "person.2")
                }
            }
            tagsMenu(for: payload)
            // View only: the change items show but are disabled (see swipeActions).
            Group {
            if payload.sequence == nil {
                Button {
                    editingPayload = payload
                } label: {
                    Label("Edit…", systemImage: "pencil")
                }
            }
            if payload.isFinished {
                Button {
                    repeatTimer(payload)
                } label: {
                    Label("Repeat", systemImage: "arrow.clockwise")
                }
            } else if payload.isPending() {
                Button {
                    startEarly(payload)
                } label: {
                    Label("Start Now", systemImage: "play.fill")
                }
            } else {
                Button {
                    togglePause(payload)
                } label: {
                    Label(payload.isPaused ? "Resume" : "Pause",
                          systemImage: payload.isPaused ? "play.fill" : "pause.fill")
                }
                Menu {
                    ForEach([1, 5, 10, 15, 30], id: \.self) { minutes in
                        Button(String(localized: "+\(minutes) min")) { extend(payload, by: TimeInterval(minutes * 60)) }
                    }
                    Button(String(localized: "Custom…")) { customExtendPayload = payload }
                } label: {
                    Label(String(localized: "Add Time"), systemImage: "plus")
                }
            }
            }
            .disabled(TimerStore.isReadOnly(id: payload.id))
            Button(role: .destructive) {
                requestDelete(payload)
            } label: {
                Label(removalTitle(for: payload), systemImage: "trash")
            }
        }
    }

    /// Arms the finished-alert for a payload — an AlarmKit alarm when either the alarm
    /// or vibration toggle is on (rings through silent/Focus, full-screen Stop/Repeat
    /// panel, survives force-quit; either kind now), a local notification only when
    /// both are off — plus the custom Live Activity, which only backs that both-off
    /// case: AlarmKit runs its own Live Activity whenever it owns the alert, so
    /// starting ours too would double it up (the "too many Live Activities" bug). See
    /// AlarmController.ownsAlert. Paused/expired payloads are handled inside
    /// `reschedule`.
    /// The AlarmKit permission changed: every timer was armed for the old answer (alarms
    /// or fallback notifications). Unfinished ones only — re-arming a finished timer
    /// cancels an alert that may be ringing (sequences keep a ringing occurrence anyway).
    private func rearmAfterPermissionChange() {
        for payload in timers.map({ $0.advancedSequence() }) where !payload.isExpired {
            armAlerts(for: payload)
        }
    }

    /// Scheduled sequences whose waiting card is due now (within
    /// `LiveActivityController.scheduleWindow`) and that use the custom card at all.
    static func needingScheduledCard(_ payloads: [TimerPayload], at date: Date = Date(),
                                     usesCustomCard: (TimerPayload) -> Bool) -> [TimerPayload] {
        payloads.filter { LiveActivityController.shouldSchedule($0, at: date) && usesCustomCard($0) }
    }

    private func armAlerts(for payload: TimerPayload) {
        TimerArming.arm(payload)
    }

    /// Same wording as the detail screen: the owner of a shared timer deletes it for
    /// everyone (after confirming), someone it was shared with only removes their copy.
    private func removalTitle(for payload: TimerPayload) -> String {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isShared else { return String(localized: "Delete") }
        return link.isOwner ? String(localized: "Delete for Everyone") : String(localized: "Remove from My Timers")
    }

    private func rearmAfterSharingChange(ids: [String]) {
        timers = TimerStore.loadAll()
        for payload in timers where ids.contains(payload.id) && !payload.isExpired {
            armAlerts(for: payload)
        }
        WatchSyncController.pushCurrentState()
    }

    private func manageSharing(_ payload: TimerPayload) {
        CloudSyncController.fetchShareResult(for: payload) { result in
            switch result {
            case .share(let share, let container):
                managedShare = (CloudShareItem(share: share, container: container), payload.id)
            case .gone:
                showSharingNote(String(localized: "“\(payload.label)” is no longer shared with you."))
            case .unreachable:
                Task { @MainActor in showSharingNote(ShareInvites.failureText(for: await ShareInvites.iCloudProblem())) }
            }
        }
    }

    private func requestDelete(_ payload: TimerPayload) {
        if let link = CloudLinkStore.get(timerID: payload.id), link.isOwner, link.isShared {
            deleteForEveryonePayload = payload
        } else {
            delete(payload)
        }
    }

    /// Everything on this device for a timer — store, alerts, card, row — without
    /// touching its CloudLink or the record.
    private func removeLocally(_ payload: TimerPayload) {
        stopInAppAlertIfRinging(for: payload.id, stored: nil)
        TimerStore.delete(id: payload.id)
        TimerReminders.cancel(id: payload.id)
        AlarmController.clear(payload)
        LiveActivityController.end(id: payload.id)
        WatchSyncController.pushCurrentState()
        timers.removeAll { $0.id == payload.id }
        // iPad: don't leave the detail column on a deleted timer.
        navigationPath.removeAll { $0 == payload.id }
        sharedPath.removeAll { $0 == payload.id }
    }

    private func delete(_ caller: TimerPayload) {
        // The stored copy, not the row's or detail screen's (which can lag): that's
        // what Undo brings back (removal audit #8).
        let payload = TimerStore.loadAll().first { $0.id == caller.id } ?? caller
        let link = CloudLinkStore.get(timerID: payload.id)
        // `TimerStore.delete` clears a Stop; Undo puts it back (1.0.14 C5 #8).
        let acknowledged = TimerStore.isFinishAcknowledged(id: payload.id)
        let readOnly = TimerStore.isReadOnly(id: payload.id)
        let seenEnd = TimerStore.celebrationSeenEnd(id: payload.id)
        // Removed from the list: an unanswered offer of it is answered.
        UnansweredOffers.remove(payload.id)
        removeLocally(payload)
        if let link, link.isOwner, link.isShared {
            // Already confirmed in a dialog, and it reaches everyone — no Undo.
            CloudSyncController.pushDelete(id: payload.id)
            return
        }
        // A share stays joined while Undo is offered, marked left so a pull in the
        // meantime doesn't bring the timer back; `finishUndoableDeletion` drops it.
        finishUndoableDeletion()
        if link != nil {
            CloudLinkStore.markLeft(timerID: payload.id)
            CloudLinkStore.setUndoPending(timerID: payload.id, true)
        }
        undoableDeletion = payload
        undoableLeavesShare = link.map { !$0.isOwner } ?? false
        undoableAcknowledged = acknowledged
        undoableReadOnly = readOnly
        undoableHadLink = link != nil
        undoableSeenEnd = seenEnd
        UndoWindow.announce(String(localized: "Removed “\(payload.label)”"))
        undoTask = Task {
            try? await Task.sleep(for: .seconds(UndoWindow.seconds))
            guard !Task.isCancelled else { return }
            finishUndoableDeletion()
        }
        #if DEBUG && targetEnvironment(simulator)
        // UI test: the owner's Delete for Everyone arriving inside the Undo window, as a
        // pull applies it (`TimerArming.removeDeleted` drops the link).
        if ProcessInfo.processInfo.arguments.contains("-OwnerDeletesDuringUndo"), link != nil {
            CloudLinkStore.remove(timerID: payload.id)
        }
        #endif
    }

    private func finishUndoableDeletion() {
        undoTask?.cancel()
        undoTask = nil
        guard let deleted = undoableDeletion else { return }
        undoableDeletion = nil
        CloudLinkStore.setUndoPending(timerID: deleted.id, false)
        // Participant: drops the CloudLink (never the shared record). Local: no-op.
        CloudSyncController.pushDelete(id: deleted.id)
    }

    private func undoDeletion() {
        undoTask?.cancel()
        undoTask = nil
        guard let deleted = undoableDeletion else { return }
        undoableDeletion = nil
        CloudLinkStore.setUndoPending(timerID: deleted.id, false)
        if CloudLinkStore.undoFindsShareGone(leftShare: undoableLeavesShare, linkNow: CloudLinkStore.get(timerID: deleted.id), hadLink: undoableHadLink) {
            deletedOnOtherDevice = !undoableLeavesShare
            ownerDeletedLabel = deleted.label
            Task {
                try? await Task.sleep(for: .seconds(4))
                if ownerDeletedLabel == deleted.label { ownerDeletedLabel = nil }
            }
            return
        }
        CloudLinkStore.clearLeft(timerID: deleted.id)
        let restored = deleted.advancedSequence()
        // A Stop belongs to one finish: not to a later one the advance moved to.
        TimerStore.restore(restored, finishAcknowledged: undoableAcknowledged && !TimerStore.finishMoved(from: deleted, to: restored))
        // View-only before the arming, so its alarm gets Open, not Repeat/Next; read
        // back from iCloud below as well (an offline refresh changed nothing).
        if undoableReadOnly { TimerStore.setReadOnly(id: restored.id, true) }
        // A celebration's moment already seen isn't shown again.
        if let seen = undoableSeenEnd {
            TimerStore.markCelebrationSeen(id: restored.id, end: seen)
        }
        armAlerts(for: restored)
        // Already back meanwhile (a bubble's copy, an offer): one row.
        timers.removeAll { $0.id == restored.id }
        timers.append(restored)
        if !restored.isExpired { armedIDs.insert(restored.id) }
        WatchSyncController.pushCurrentState()
        // `TimerStore.delete` cleared the view-only flag; read it back from CloudKit.
        if CloudLinkStore.get(timerID: restored.id) != nil {
            CloudSyncController.refreshPermissions(for: [restored.id]) { timers = TimerStore.loadAll() }
            // A remote change skipped while Undo was offered (tokens held, see
            // `setUndoPending`) comes in now.
            pullCloudChanges()
        }
    }

    private func sharingNoteToast(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityIdentifier("sharingNote")
    }

    /// Queues a note; each shows for 5 s (longer under VoiceOver, which also reads it).
    private func showSharingNote(_ text: String) {
        guard !sharingNotes.contains(text) else { return }
        sharingNotes.append(text)
        if sharingNotes.count == 1 { advanceSharingNotes() }
    }

    private func advanceSharingNotes() {
        guard let current = sharingNotes.first else { return }
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: current)
        }
        Task {
            var seconds: Double = UIAccessibility.isVoiceOverRunning ? 10 : 5
            #if DEBUG
            // UI tests: a note shown at launch may be gone before the test looks.
            if ProcessInfo.processInfo.arguments.contains("-SharingNoteStays") { seconds = 60 }
            #endif
            try? await Task.sleep(for: .seconds(seconds))
            guard sharingNotes.first == current else { return }
            sharingNotes.removeFirst()
            advanceSharingNotes()
        }
    }

    /// E4: shared-with-you timers a pull removed (here or in the background), told once.
    private func tellGoneShares() {
        // Only while on screen: a background pull's post took the note and its toast ran
        // out unseen (cross-check). The move to the front tells it.
        guard scenePhase == .active else { return }
        for label in CloudLinkStore.takeGoneShares() {
            showSharingNote(String(localized: "“\(label)” is no longer shared with you."))
        }
    }

    private func refreshWaitingRequests() {
        waitingRequests = SharedRoom.waiting(ShareInvites.PendingRequests.all())
    }

    private func ownerDeletedToast(_ label: String) -> some View {
        Text(deletedOnOtherDevice ? "“\(label)” was deleted on another device." : "“\(label)” was deleted by the owner.")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityIdentifier("ownerDeletedToast")
    }

    private func undoToast(for payload: TimerPayload) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Removed “\(payload.label)”")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if undoableLeavesShare {
                    // Leaving a per-person share ends this person's invite; after Undo,
                    // only the owner can let them back in (owner's pick A, 2026-12-17).
                    Text("To get it back later, ask the owner.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Undo") { undoDeletion() }
                .buttonStyle(.glassPill)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: undoableLeavesShare ? AnyShape(RoundedRectangle(cornerRadius: 22)) : AnyShape(Capsule()))
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
    }

    /// Deleting (locally, or remotely via CloudKit) a timer whose in-app alarm /
    /// vibration loop is sounding used to leave it — and the "Time's up" banner —
    /// running for a timer that no longer exists. Stops them when the deleted timer is
    /// finished and no other finished-and-still-ringing timer remains to justify them.
    /// `stored`: the timer's copy now (nil: deleted). Only this timer's ring ends, and
    /// only if its finish moved, it was paused or stopped, or it's gone (`InAppRinging`).
    private func stopInAppAlertIfRinging(for id: String, stored: TimerPayload?) {
        // Only when a ring ended: this runs for every unfinished timer on a store change,
        // and dropping one about to cross zero lost its finish on the next tick.
        if ringing.check(id, stored: stored) { armedIDs.remove(id) }
    }

    private func togglePause(_ payload: TimerPayload) {
        let updated = payload.isPaused ? payload.resumed() : payload.paused()
        applyMutation(updated, action: updated.isPaused ? "paused" : "resumed")
    }

    private func extend(_ payload: TimerPayload, by interval: TimeInterval) {
        applyMutation(payload.extended(by: interval), action: "extended")
    }

    /// Restart a finished timer/countdown in place (same id, original duration).
    private func repeatTimer(_ payload: TimerPayload) {
        ringing.release(payload.id)
        armedIDs.remove(payload.id)
        applyMutation(payload.repeated(), action: "repeated")
    }

    /// Edit sheet save. A countdown moved from finished to a future date is running
    /// again — silence its in-app alert first (needs the pre-edit, finished copy still
    /// in `timers`), the same cleanup `repeatTimer` does.
    private func applyEdit(_ edited: TimerPayload) {
        if timers.first(where: { $0.id == edited.id })?.isFinished == true && !edited.isFinished {
            stopInAppAlertIfRinging(for: edited.id, stored: edited)
        }
        applyMutation(edited, action: "edited")
    }

    /// "Start Now" on a pending sequence -- reuses `repeated(at:)` rather than adding a
    /// new model function: a pending sequence is already sitting at phase 0/loop 0
    /// (never advanced or stepped), so "reset to phase 0/loop 0, endDate = now +
    /// phase0.duration, clear scheduledStartDate" is exactly "start now," with no
    /// sequence-specific logic beyond what `repeated()` already does. Not `repeatTimer`
    /// (above) -- this was never alerting, so there's no alarm/vibration to stop and no
    /// `armedIDs` entry to clear.
    private func startEarly(_ payload: TimerPayload) {
        applyMutation(payload.repeated(), action: "startedEarly")
    }

    /// Shared by the row's swipe/context-menu actions and TimerDetailView's own controls
    /// (both mutate a timer the same way). The mutation always applies immediately —
    /// gating it behind the name prompt risked the alert not presenting from a pushed
    /// TimerDetailView and silently dropping the pause/extend. The prompt runs alongside,
    /// not in front of it: if no name is set yet, this push writes "Someone"
    /// (DisplayNameStore's documented fallback) and the next one picks up whatever the
    /// person enters.
    /// A change to an existing timer applies only while it is stored.
    static func isStillStored(_ id: String, in stored: [TimerPayload]) -> Bool {
        stored.contains(where: { $0.id == id })
    }

    private func applyMutation(_ updated: TimerPayload, action: String) {
        // View-only share: the controls are hidden, and CloudKit would refuse the write.
        guard !TimerStore.isReadOnly(id: updated.id) else { return }
        // Deleted meanwhile (a pull removed it while its detail or Add Time sheet stayed
        // open): saving brought it back here, and with Sync with iCloud on uploaded it
        // to every device again (audit 2026-12-17, M2).
        guard Self.isStillStored(updated.id, in: TimerStore.loadAll()) else { return }
        // A person's change: an earlier occurrence's alert still ringing is over.
        AlarmController.endRingingForChange(timerID: updated.id)
        apply(updated, action: action)
        // Shared with a FaceTime call (SharePlayController): tell the others.
        SharePlayController.shared.send(updated)
        if CloudLinkStore.get(timerID: updated.id)?.isShared == true {
            promptForNameIfNeeded()
        }
    }

    /// Fire-and-forget version for call sites that don't need to wait on the result
    /// (mutations — see applyMutation). No-ops if a name is already set.
    private func promptForNameIfNeeded() {
        guard DisplayNameStore.shouldPrompt else { return }
        // A change saved from inside a sheet (Edit, Custom extend): an alert asked for
        // under it was dropped, and the flag stuck true, so a later Share asked for the
        // name again by setting an unchanged flag and nothing opened (audit A4). The next
        // change made outside a sheet asks.
        guard !presentsSomething() else { return }
        showingNamePrompt = true
    }

    /// Runs `then` immediately if a display name is already set (DisplayNameStore); else
    /// prompts once and runs `then` after Continue/Skip. Only used for the Share… flow,
    /// where the prompt has to resolve before the share sheet opens (two presentations at
    /// once would fight each other) — see DisplayNameStore.swift for the skip fallback.
    private func withDisplayName(_ then: @escaping () -> Void) {
        guard DisplayNameStore.shouldPrompt else {
            then()
            return
        }
        pendingNameCompletion = then
        if showingNamePrompt {
            // Stuck from a prompt that never showed: set it again so it opens.
            showingNamePrompt = false
            DispatchQueue.main.async { showingNamePrompt = true }
        } else {
            showingNamePrompt = true
        }
    }

    /// `rearm: false` only for the foreground tick's sequence advance while AlarmKit is
    /// presenting the just-finished phase's alert — see checkForNewlyExpired.
    private func apply(_ updated: TimerPayload, action: String = "updated", rearm: Bool = true, push: Bool = true) {
        TimerStore.save(updated)
        if rearm {
            armAlerts(for: updated)
        } else if updated.sequence != nil, !updated.isExpired, !updated.isPaused, AlarmController.usesCustomCard(for: updated) {
            // The ticks advance past an AlarmKit phase without re-arming (that would
            // touch the alert on screen). A quiet phase after it still needs its custom
            // card, which only `armAlerts` started — it went the whole phase without one,
            // and the next foreground saw nothing changed. The card alone never touches
            // AlarmKit (same as the `pendingIDs` start in `checkForNewlyExpired`).
            LiveActivityController.start(for: updated)
        }
        // Advancing by the clock is a projection of the same shared schedule, not
        // a user mutation. Pushing it could overwrite a remote pause/step/extend.
        if push, action != "sequenceAdvanced" { CloudSyncController.pushUp(updated, action: action) }
        WatchSyncController.pushCurrentState()
        if let index = timers.firstIndex(where: { $0.id == updated.id }) {
            timers[index] = updated
        } else {
            timers.append(updated)
        }
        // An open TimerDetailView (always on screen on iPad, beside the list) holds its
        // own @State copy: a swipe/context-menu change here left it stale, and its next
        // tap saved that stale copy back — un-pausing, reverting an Edit, for everyone.
        // Not for the clock-driven advance: the detail advances on its own tick, and this
        // view's observer would stop an in-app phase alert that just started ringing.
        if action != "sequenceAdvanced" {
            NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
        }
    }

    /// A newly created plain timer/countdown (sheet, recent chip, Quick Action): apply it
    /// and remember it in RecentTimersStore (timers only — see that file).
    private func startNew(_ payload: TimerPayload, fromRecent recent: RecentTimer? = nil) {
        selectedTab = .mine
        // Recents carry tags and notes: before `apply`, so the card shows them at once.
        if let key = recent?.id ?? RecentTimer.key(for: payload) {
            TimerTagStore.update { $0.adopt(timerID: payload.id, recentKey: key) }
            TimerPhotos.adopt(timerID: payload.id, recentKey: key)
            organizer = TimerTagStore.load()
        }
        apply(payload)
        RecentTimersStore.record(payload)
        RecentTimersSync.refresh()
    }

    enum WaitingOpen: Equatable {
        case link(URL?)
        case quickAction(String)
    }

    /// Whether opening a link must wait for an open sheet: only one that would present
    /// the offer sheet (a timer not here yet), never while that offer is what's showing
    /// (a second link replaces it, as before).
    static func linkMustWait(offersSheet: Bool, somethingPresented: Bool, offerShowing: Bool) -> Bool {
        offersSheet && somethingPresented && !offerShowing
    }

    /// Anything presented over the list: a sheet, a cover, an alert, the share sheet.
    private func presentsSomething() -> Bool {
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        return root?.presentedViewController != nil
    }

    private func waitForSheets(_ open: WaitingOpen) {
        waitingOpen = open
        guard waitingDrain == nil else { return }
        waitingDrain = Task { @MainActor in
            drain: while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard waitingOpen != nil else { break drain }
                if !presentsSomething() { break drain }
            }
            waitingDrain = nil
            guard !Task.isCancelled, let next = waitingOpen else { return }
            waitingOpen = nil
            switch next {
            case .link(let url): handleIncoming(url: url)
            case .quickAction(let type): openQuickAction(type)
            }
        }
    }

    private func openQuickAction(_ type: String) {
        if type.hasPrefix(RecentTimersSync.quickActionPrefix) {
            let id = String(type.dropFirst(RecentTimersSync.quickActionPrefix.count))
            if let recent = RecentTimersStore.all().first(where: { $0.id == id }) {
                startNew(recent.payload(), fromRecent: recent)
                RecentTimersStore.record(recent)
                RecentTimersSync.refresh()
            }
            return
        }
        guard type == "newTimer" || type == "newCountdown" else { return }
        if presentsSomething() { return waitForSheets(.quickAction(type)) }
        switch type {
        case "newTimer": openNew(.timer)
        case "newCountdown": openNew(.countdown)
        default: return
        }
    }

    /// A timer from a SharePlay session: added if new, adopted only when its `upd`
    /// stamp is newer than ours (same rule as a re-opened link).
    private func receiveFromSharePlay(_ parsed: TimerPayload) {
        // Same rules as a re-opened link (handleIncoming): CloudKit is authoritative for a
        // linked timer — adopting the call's copy re-pushed every field, overwrote who
        // changed it, and rolled back a newer change from someone outside the call — and
        // a view-only share can't be changed here at all.
        // `isShared`, not "has a link": a timer merely synced between this person's own
        // devices has an owner link too, and must still follow the call.
        guard SharePlayController.accepts(parsed, stored: timers.first(where: { $0.id == parsed.id }),
                                          isShared: CloudLinkStore.get(timerID: parsed.id)?.isShared == true,
                                          isReadOnly: TimerStore.isReadOnly(id: parsed.id)) else { return }
        apply(parsed.advancedSequence(), action: "updatedFromLink")
    }

    /// Every accept-retry change goes through here: the Shared tab's Joining rows come
    /// from these marks, and a change to them alone reloads nothing else.
    private func setAcceptRetry(_ id: String, link: URL?) {
        CloudLinkStore.setAcceptRetry(timerID: id, link: link)
        DispatchQueue.main.async { sharedReloads += 1 }
    }

    /// The offer can't be swiped away once its accept joined the share (pick C). Pure.
    static func offerNeedsAnswer(link: CloudLink?, joinedByThisOffer: Bool) -> Bool {
        // Joined with no link yet (re-offered while iCloud can't answer) too: a swipe there
        // marked it left with the account still on the share (audit 2026-12-20 #5).
        if link?.isOwner == true { return false }
        return joinedByThisOffer
    }

    static func notNowLeavesShare(tappedNotNow: Bool, joinedByThisOffer: Bool) -> Bool {
        tappedNotNow && joinedByThisOffer
    }

    /// A declined offer with no link and no accept in flight (iCloud didn't answer):
    /// settled by what the offer knew (`UnansweredOffers.unlinkedDecline`). Every case
    /// forgets the decline in this process (audit 2026-12-20 #4: a plain link's id stayed
    /// declined, and a later link made another way was removed at the next sheet close).
    private func settleUnlinkedDecline(_ id: String) {
        OfferTrace.note(id, "settle \(UnansweredOffers.unlinkedDecline(entry: UnansweredOffers.get(id), notNowTapped: notNowTapped.contains(id)))")
        switch UnansweredOffers.unlinkedDecline(entry: UnansweredOffers.get(id), notNowTapped: notNowTapped.contains(id)) {
        case .none: break
        case .drop: UnansweredOffers.remove(id)
        case .hide:
            UnansweredOffers.remove(id)
            CloudLinkStore.markLeft(timerID: id)
        case .checkLater: UnansweredOffers.markDeclined(id)
        case .hideAskAgain:
            UnansweredOffers.markHidden(id)
            CloudLinkStore.markLeft(timerID: id)
        }
        notNowTapped.remove(id)
        declinedShareIDs.remove(id)
    }

    /// An offer declined offline, now that iCloud may answer: whether the account is on
    /// the share is read without accepting (an accept would join it, audit #1). Not on it
    /// → forgotten; on it and this offer joined → left (pick 1A); on it otherwise → hidden
    /// on this phone only, since the join may have been made on another device (owner's
    /// pick 2026-12-20).
    private func checkDeclinedOffer(_ id: String, url: URL) {
        guard let shareString = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ckshare" })?.value,
              let shareURL = URL(string: shareString) else { return UnansweredOffers.remove(id) }
        acceptingOffers[id, default: 0] += 1
        CloudSyncController.shareMembership(from: shareURL) { membership in
            DispatchQueue.main.async {
                let left = acceptingOffers[id, default: 1] - 1
                acceptingOffers[id] = left > 0 ? left : nil
                // Answered meanwhile (the link opened again, Add, a removal): that answer stands.
                guard incomingPayload?.id != id, let entry = UnansweredOffers.get(id), entry.declined else { return }
                OfferTrace.note(id, "afterCheck \(membership)")
                let link = CloudLinkStore.get(timerID: id)
                switch UnansweredOffers.afterCheck(entry, membership: membership) {
                case .wait: return
                case .drop:
                    UnansweredOffers.remove(id)
                    let queued = CloudLinkStore.pendingLeaves().contains { $0.timerID == id }
                    if UnansweredOffers.dropClearsLeft(hasLink: link != nil, leaveQueued: queued) {
                        CloudLinkStore.clearLeft(timerID: id)
                    }
                case .hide:
                    UnansweredOffers.remove(id)
                    guard UnansweredOffers.mayLeaveOrRemove(link: link) else { return }
                    if let copy = TimerStore.loadAll().first(where: { $0.id == id }) { removeLocally(copy) }
                    if CloudLinkStore.get(timerID: id) != nil {
                        CloudSyncController.pushDelete(id: id, leavingShare: false)
                    } else {
                        CloudLinkStore.markLeft(timerID: id)
                    }
                    sharedReloads += 1
                case .leave:
                    leaveJoinedShare(id, shareURL: shareURL)
                }
            }
        }
    }

    /// Leaves a share this account is on and this offer joined. Its accept only finds the
    /// link (already a member, so it joins nothing), then the usual leave.
    private func leaveJoinedShare(_ id: String, shareURL: URL) {
        guard UnansweredOffers.mayLeaveOrRemove(link: CloudLinkStore.get(timerID: id)) else {
            return UnansweredOffers.remove(id)
        }
        guard CloudLinkStore.get(timerID: id) == nil else {
            if let copy = TimerStore.loadAll().first(where: { $0.id == id }) { removeLocally(copy) }
            CloudSyncController.pushDelete(id: id, leavingShare: true)
            UnansweredOffers.remove(id)
            sharedReloads += 1
            return
        }
        acceptingOffers[id, default: 0] += 1
        CloudLinkStore.setAcceptInFlight(timerID: id, true)
        // Never joins: a share the account isn't on any more is left alone.
        CloudSyncController.acceptShare(from: shareURL, stillWanted: { false }) { accepted in
            CloudLinkStore.setAcceptInFlight(timerID: id, false)
            DispatchQueue.main.async {
                let left = acceptingOffers[id, default: 1] - 1
                acceptingOffers[id] = left > 0 ? left : nil
                guard incomingPayload?.id != id, UnansweredOffers.get(id)?.declined == true else { return }
                guard accepted != nil else { return }
                if let copy = TimerStore.loadAll().first(where: { $0.id == id }) { removeLocally(copy) }
                CloudSyncController.pushDelete(id: id, leavingShare: true)
                UnansweredOffers.remove(id)
                sharedReloads += 1
            }
        }
    }

    /// This offer's accept joined the share: in this run, or an earlier one that went
    /// away unanswered (UnansweredOffers).
    static func offerJoined(_ id: String) -> Bool {
        CloudSyncController.joinedByThisAccept(id) || UnansweredOffers.joined(id)
    }

    /// Runs when the add-confirmation sheet closes (Add, Not Now or a swipe), or a
    /// second link replaced it. A declined timer is hidden (removed from this phone, its
    /// link dropped and marked left, never touching the shared record); Not Now on a
    /// share this offer joined also leaves it.
    private func leaveDeclinedShares() {
        // A real dismissal (Add, Not Now, swipe) has already cleared `incomingPayload`.
        // Still set means a second link replaced the sheet, or an accept callback called
        // in: the offer on screen isn't decided yet.
        if incomingPayload == nil {
            if let offered = lastOfferedShareID, offered != addedOfferID { declinedShareIDs.insert(offered) }
            lastOfferedShareID = nil
            addedOfferID = nil
        }
        let stored = TimerStore.loadAll()
        for id in declinedShareIDs where id != incomingPayload?.id {
            // No link yet: the accept is still in flight and calls back in here when it
            // lands (its result decides whether the offer joined, so the remembered offer
            // stays until then).
            guard let link = CloudLinkStore.get(timerID: id) else {
                // Nothing in flight either (it failed offline): settled now.
                if acceptingOffers[id] == nil { settleUnlinkedDecline(id) }
                continue
            }
            if link.isOwner {
                UnansweredOffers.remove(id)
                // This person's own timer, opened on a device that didn't have it. Nothing
                // to leave — but the link the accept set made later pulls deliver it
                // anyway. Only a link this offer's accept created (no link and no stored
                // copy when offered): any other owner link is a timer that really lives
                // here. With Sync with iCloud on it belongs here regardless.
                if freshOfferIDs.contains(id), !CloudSyncController.syncOwnTimers {
                    if let copy = stored.first(where: { $0.id == id }) { removeLocally(copy) }
                    CloudLinkStore.remove(timerID: id)
                    CloudSyncController.SyncBase.remove(timerID: id)
                }
                declinedShareIDs.remove(id)
                freshOfferIDs.remove(id)
                continue
            }
            // The accept links the share before the person decides, so a pull while the
            // sheet was up (foreground, or the share's own push) may have stored and armed
            // it — "stored" doesn't mean added.
            if let copy = stored.first(where: { $0.id == id }) { removeLocally(copy) }
            // Not Now on a share this offer joined leaves it (owner's pick 1A,
            // 2026-12-20): the owner's People then shows "Removed it" and change alerts
            // stop. A swipe, a replaced sheet, or a share this Apple ID was already on
            // only hides it (leaving is account-wide; a used one-time link can't come back).
            let tapped = notNowTapped.contains(id)
            let joined = Self.offerJoined(id)
            let leaves = Self.notNowLeavesShare(tappedNotNow: tapped, joinedByThisOffer: joined)
            CloudSyncController.pushDelete(id: id, leavingShare: leaves)
            if leaves { hiddenOffers.remove(id) } else { hiddenOffers.insert(id) }
            // A joined offer a second link replaced wasn't answered: asked again at the
            // next open (pick 1), though hidden. Anything answered, or never joined, is settled.
            if tapped || !joined { UnansweredOffers.remove(id) } else { UnansweredOffers.markHidden(id) }
            CloudSyncController.forgetFreshJoin(id)
            notNowTapped.remove(id)
            declinedShareIDs.remove(id)
        }
    }

    /// Add on the confirmation sheet. A live share's record is authoritative and the
    /// sheet's copy is from the moment it was accepted: pushing it would roll back a
    /// change made since (and tell every participant "updated") — save the newest copy
    /// here instead. A plain link's snapshot goes through `apply` as before (with Sync
    /// with iCloud on, that uploads it as this person's own timer).
    /// Replaces the Add sheet with Ask to Join: adding would only make a copy that never
    /// follows the owner's timer.
    private func offerAccessRequest(_ request: CloudSyncController.AccessRequestNeeded, preview: TimerPayload, addedThisOpen: Bool) {
        let request = request.withTimerID(fallback: preview.id)
        UnansweredOffers.remove(preview.id)
        // Not Now was already tapped on this offer: don't bring it back as Ask to Join.
        if incomingPayload?.id != preview.id, declinedShareIDs.contains(preview.id) { return }
        // Add was tapped before iCloud answered. Removed here, in the turn before the
        // accept's failure callback, which would otherwise push it (Sync with iCloud) as
        // this person's own timer.
        if let copy = TimerStore.loadAll().first(where: { $0.id == preview.id }),
           Self.dropsCopyBeforeAskToJoin(addedThisOpen: addedThisOpen, stillOffered: incomingPayload?.id == preview.id,
                                         link: CloudLinkStore.get(timerID: preview.id), stored: true) {
            removeLocally(copy)
            freshOfferIDs.remove(preview.id)
        }
        let ask = AskToJoinRequest(request: request, preview: preview)
        if incomingPayload?.id == preview.id {
            freshOfferIDs.remove(preview.id)
            // Replacing the Add sheet isn't a decline: without this its onDismiss marked the
            // offer declined, and once the owner let them in, the next Add or Not Now on
            // another link left the share and removed the timer.
            lastOfferedShareID = nil
            declinedShareIDs.remove(preview.id)
            incomingPayload = nil
            // A sheet presented while another is dismissing is dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { accessRequest = ask }
        } else {
            accessRequest = ask
        }
    }

    /// What a request alert's tap does with the People sheet.
    enum PeopleSheetRequest: Equatable {
        /// Nothing: the timer is gone (it never closes what's open), or its People is open.
        case ignore
        case open(TimerPayload)
        /// Another timer's People is open: close it, then open this one.
        case replace(TimerPayload)
        /// Another sheet is up, and a sheet presented over it is dropped: on the next
        /// move to the front.
        case later

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.ignore, .ignore), (.later, .later): true
            case (.open(let a), .open(let b)), (.replace(let a), .replace(let b)): a.id == b.id
            default: false
            }
        }
    }

    static func peopleSheetRequest(for id: String, stored: [TimerPayload], showing: String?, otherSheetUp: Bool) -> PeopleSheetRequest {
        guard let payload = stored.first(where: { $0.id == id }) else { return .ignore }
        if showing == id { return .ignore }
        if otherSheetUp { return .later }
        return showing == nil ? .open(payload) : .replace(payload)
    }

    /// A request alert was tapped: this timer's share sheet (People).
    private func openPeople(_ id: String) {
        // Something presented other than the share sheet, or over it (Invite, the system
        // share sheet): presenting now would be dropped or would close it.
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        let presented = root?.presentedViewController
        let otherSheetUp = sharingPayload == nil ? presented != nil : presented?.presentedViewController != nil
        let showing = openingPeopleID ?? sharingPayload?.id
        switch Self.peopleSheetRequest(for: id, stored: TimerStore.loadAll(), showing: showing, otherSheetUp: openingPeopleID == nil && otherSheetUp) {
        case .ignore:
            ShareInvites.openPeopleFor = nil
        case .open(let payload):
            ShareInvites.openPeopleFor = nil
            sharingPayload = payload
        case .replace(let payload):
            ShareInvites.openPeopleFor = nil
            sharingPayload = nil
            openingPeopleID = payload.id
            // A sheet presented while another is dismissing is dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                // A later tap for another timer took over meanwhile.
                guard openingPeopleID == payload.id else { return }
                openingPeopleID = nil
                sharingPayload = payload
            }
        case .later:
            ShareInvites.openPeopleFor = id
        }
    }

    /// Stop Waiting on the Shared tab: this phone stops retrying. The request itself stays
    /// with the owner (iCloud has no way to take it back).
    private func stopWaiting(_ timerID: String) {
        ShareInvites.PendingRequests.stopWaiting(timerID: timerID)
        refreshWaitingRequests()
    }

    /// Requests to join sent from this phone: once the owner lets them in, joining works,
    /// so the timer is added (the request is forgotten after two weeks).
    private func checkPendingAccessRequests() {
        defer { refreshWaitingRequests() }
        // Anyone asking to join one of this person's shares (owner side).
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            Task { await ShareInvites.checkForRequests() }
        }
        for (id, entry) in ShareInvites.PendingRequests.all() {
            if Self.accessRequestSettled(link: CloudLinkStore.get(timerID: id), stored: TimerStore.loadAll().contains(where: { $0.id == id })) {
                ShareInvites.PendingRequests.set(nil, timerID: id)
                // Joined by a pull that ran first (a push in the background): still told,
                // as the retry below tells it (deeper audit P3).
                showSharingNote(SharedRoom.joinedNote(label: entry.label, ownerName: entry.ownerName))
                continue
            }
            // onAppear and the move to the front both run at launch: one accept per request.
            guard ShareInvites.PendingRequests.beginRetry(timerID: id) else { continue }
            // As every accept: no invite or private upload of this id meanwhile (H3).
            CloudLinkStore.setAcceptInFlight(timerID: id, true)
            let acceptStarted = Date()
            let gone = OnceBox()
            let followed = OnceBox()
            CloudSyncController.acceptShare(from: entry.shareURL, followedElsewhere: { followed.set() },
                                            shareGone: { gone.set() }) { payload in
                CloudLinkStore.setAcceptInFlight(timerID: id, false)
                DispatchQueue.main.async {
                    ShareInvites.PendingRequests.endRetry(timerID: id)
                    // The share is gone, or this phone follows another record with this
                    // id: no answer will ever let them in, and "Waiting for Sam" sat for
                    // two weeks (deeper audit P2, P4). Say so and stop waiting. Any other
                    // refusal keeps waiting: only those two are known to be final.
                    if payload == nil, gone.isSet || followed.isSet {
                        ShareInvites.PendingRequests.set(nil, timerID: id)
                        refreshWaitingRequests()
                        showSharingNote(followed.isSet
                            ? String(localized: "This timer is already on this phone, so this link can't join it.")
                            : String(localized: "“\(entry.label)” is no longer shared with you."))
                        return
                    }
                    guard let payload else { return }
                    // Stop Waiting was tapped while this retry ran: the join went through
                    // on iCloud, so it's left again and the copy stays as it was (sharing
                    // audit, also noted).
                    guard !ShareInvites.PendingRequests.stoppedWaiting(timerID: id, since: acceptStarted) else {
                        CloudSyncController.pushDelete(id: id)
                        refreshWaitingRequests()
                        return
                    }
                    ShareInvites.PendingRequests.set(nil, timerID: id)
                    refreshWaitingRequests()
                    declinedShareIDs.remove(id)
                    addOffered(payload, acceptStarted: acceptStarted)
                    showSharingNote(SharedRoom.joinedNote(label: entry.label, ownerName: entry.ownerName))
                }
            }
        }
    }

    /// A request to join this phone sent is settled once the timer is here, joined (a
    /// participant link). Any link wasn't enough: with Sync with iCloud on, a copy added
    /// before iCloud answered could be uploaded as this person's own timer, and its owner
    /// link dropped the request.
    /// Why a live link that can't be retried didn't join: told apart so each says what
    /// happened (deeper audit P2, P6). Pure.
    static func joinProblem(followedElsewhere: Bool, shareGone: Bool) -> AddSharedTimerSheet.JoinProblem {
        followedElsewhere ? .alreadyYours : shareGone ? .gone : .couldNotJoin
    }

    static func accessRequestSettled(link: CloudLink?, stored: Bool) -> Bool {
        link?.isOwner == false && stored
    }

    /// Ask to Join arrived for a link whose copy was added (Add tapped before iCloud
    /// answered): that copy never follows the owner's timer, so it goes, as in Messages.
    /// Only a copy this open added (`addedThisOpen`): a timer already here stays.
    static func dropsCopyBeforeAskToJoin(addedThisOpen: Bool, stillOffered: Bool, link: CloudLink?, stored: Bool) -> Bool {
        addedThisOpen && !stillOffered && link == nil && stored
    }

    /// `acceptStarted`: a join just let in (a request). The shared timer wins over the
    /// private copy kept while asking, unless that copy changed during the accept (as for
    /// a link, owner's call #2): kept, the copy's old end and name went to everyone with
    /// its next change, planned against the shared record (sharing audit #3).
    private func addOffered(_ accepted: TimerPayload, acceptStarted: Date? = nil) {
        selectedTab = .mine
        addedOfferID = accepted.id
        let offeredLink = UnansweredOffers.get(accepted.id).flatMap { URL(string: $0.url) }
        UnansweredOffers.remove(accepted.id)
        hiddenOffers.remove(accepted.id)
        // Added: a later offer of this id must not read this join as one Not Now undoes.
        CloudSyncController.forgetFreshJoin(accepted.id)
        guard CloudLinkStore.get(timerID: accepted.id) != nil else {
            // Its accept still in flight: shown as Joining in Shared, and tried again at
            // the next foreground if Timer goes away before it lands. Before, nothing showed
            // it, and a kill meanwhile left it a copy for good.
            if acceptingOffers[accepted.id] != nil, let offeredLink {
                setAcceptRetry(accepted.id, link: offeredLink)
            }
            apply(accepted.advancedSequence())
            return
        }
        let stored = TimerStore.loadAll().first(where: { $0.id == accepted.id })
        if let acceptStarted, let stored {
            if stored.keepsChangeMadeDuringAccept(over: accepted, acceptStarted: acceptStarted, wasOnShare: false) {
                apply(stored.advancedSequence(), action: "updated")
            } else {
                apply(accepted.advancedSequence(), action: "added", push: false)
            }
            return
        }
        let newest = stored ?? accepted
        apply(newest.advancedSequence(), action: "added", push: false)
    }

    /// Universal link / App Clip handoff into the full app. A timer already in the local
    /// store adopts the link's snapshot only when its `upd` stamp is strictly newer and
    /// the timer has no CloudLink (`shouldAdopt`; same in the Messages extension); a
    /// genuinely new one surfaces the add-confirmation sheet instead of merging straight in.
    ///
    /// A `ckshare` query param means the sender's Messages extension successfully created
    /// a live-synced timer — accept it in the background and upgrade the stored copy to
    /// the authoritative cloud record once that resolves. This runs on EVERY open of the
    /// link, not just the first — re-tapping the same link (including the sender checking
    /// their own sent link) must still (re-)establish CloudLink, or later pause/resume/
    /// extend on this device silently has nothing to push to. Absence of the param (or a
    /// failed accept) leaves the plain-link snapshot exactly as it was — no regression.
    private func handleIncoming(url: URL?) {
        guard let parsed = TimerPayload.from(url: url) else {
            // Said, as the Clip says it: the app did nothing at all for a link it
            // couldn't read, which looked like it hadn't opened (deeper audit P12).
            // Only a link that carries timer data (a bare /timer link opens the app).
            if let url, URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.isEmpty == false {
                showSharingNote(String(localized: "This link can't be opened."))
            }
            return
        }
        // The store, not the list in memory: on a warm resume the link can come before the
        // list reloads, and a timer just joined in Messages was offered again, where Not
        // Now removed it (deeper audit P13).
        let known = TimerStore.loadAll()
        if known.contains(where: { $0.id == parsed.id }), !timers.contains(where: { $0.id == parsed.id }) {
            // Armed as the store-change reload arms a timer new to the list (it won't,
            // once the list holds it).
            let added = known.filter { stored in !timers.contains(where: { $0.id == stored.id }) }
            timers = known
            for payload in added where !payload.isExpired { armAlerts(for: payload) }
        }
        // Before anything else (no accept, no declined-list change): the offer would close
        // an open sheet. A stored timer's link presents nothing and runs now.
        if Self.linkMustWait(offersSheet: !known.contains(where: { $0.id == parsed.id }),
                             somethingPresented: presentsSomething(), offerShowing: incomingPayload != nil) {
            return waitForSheets(.link(url))
        }
        // Opening the link again is a fresh offer, even after an earlier Not Now.
        _ = Self.withdrawnOffers.withLock { $0.remove(parsed.id) }
        declinedShareIDs.remove(parsed.id)
        notNowTapped.remove(parsed.id)
        hiddenOffers.remove(parsed.id)
        if let stored = timers.first(where: { $0.id == parsed.id }) {
            // A re-shared plain link carrying newer state (the sender extended/paused
            // and sent it again) updates the copy we have. CloudKit-linked timers are
            // already kept current by sync — never let a link snapshot override that.
            if CloudLinkStore.get(timerID: parsed.id) == nil, stored.shouldAdopt(parsed) {
                apply(parsed, action: "updatedFromLink")
            }
        } else {
            // A second link while the sheet still offers the first: the first is declined
            // (its accept may already have joined the share).
            if let shown = incomingPayload, shown.id != parsed.id {
                declinedShareIDs.insert(shown.id)
                _ = Self.withdrawnOffers.withLock { $0.insert(shown.id) }
            }
            lastOfferedShareID = parsed.id
            // The same link tapped again while its offer shows is that offer, not a new
            // one: its join mark and the copy on screen (maybe already the accepted one)
            // stay (audit 2026-12-20).
            if incomingPayload?.id != parsed.id {
                incomingPayload = parsed
                // A new offer starts clean: an earlier offer's join mark (an Add before its
                // accept landed, a retry that joined without a sheet) and its join problem.
                CloudSyncController.forgetFreshJoin(parsed.id)
                joinProblems[parsed.id] = nil
                if CloudLinkStore.get(timerID: parsed.id) == nil, !TimerStore.loadAll().contains(where: { $0.id == parsed.id }) {
                    freshOfferIDs.insert(parsed.id)
                }
            }
        }

        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let shareString = components.queryItems?.first(where: { $0.name == "ckshare" })?.value,
              let shareURL = URL(string: shareString) else { return }

        // Not here before this open: a copy that Add saves before iCloud answers is this
        // open's, and goes if the answer is Ask to Join.
        let newThisOpen = CloudLinkStore.get(timerID: parsed.id) == nil && !TimerStore.loadAll().contains(where: { $0.id == parsed.id })
            && !timers.contains(where: { $0.id == parsed.id })
        // No private-copy upload (Sync with iCloud) while this accept is in flight.
        CloudLinkStore.setAcceptInFlight(timerID: parsed.id, true)
        acceptingOffers[parsed.id, default: 0] += 1
        OfferTrace.note(parsed.id, "acceptStart")
        let acceptStarted = Date()
        let wasOnShare = CloudLinkStore.get(timerID: parsed.id)?.isShared == true
        // Owner's pick 1 (2026-12-20): remembered from the moment the offer shows, so a
        // Timer that goes away mid-accept still asks again; this accept's result then
        // marks it joined or drops it (`UnansweredOffers.outcome`). An offer already
        // remembered (a re-tap, a re-offer) keeps its date and mark.
        var createdHere = false
        let offerShown = incomingPayload?.id == parsed.id
        if incomingPayload?.id == parsed.id, !wasOnShare {
            createdHere = UnansweredOffers.add(parsed.id, url: url)
        }
        let joinedFresh = OnceBox()
        let askedToJoin = OnceBox()
        let followed = OnceBox()
        let gone = OnceBox()
        let withheld = OnceBox()
        let mayRetry = OSAllocatedUnfairLock(initialState: false)
        CloudSyncController.acceptShare(from: shareURL, needsRequest: { request in
            askedToJoin.set()
            DispatchQueue.main.async { offerAccessRequest(request, preview: parsed, addedThisOpen: newThisOpen) }
        }, failed: { retryable in mayRetry.withLock { $0 = retryable } },
           joinedFresh: { joinedFresh.set() },
           checkedMembership: { UnansweredOffers.recordMembership(parsed.id, wasMember: $0) },
           stillWanted: { !Self.withdrawnOffers.withLock { $0.contains(parsed.id) } },
           withheld: { withheld.set() },
           followedElsewhere: { followed.set() }, shareGone: { gone.set() }) { authoritative in
            CloudLinkStore.setAcceptInFlight(timerID: parsed.id, false)
            // The sheet reads the new link and join mark on this re-render (the accepted
            // copy alone may equal the one shown, and SwiftUI then skips the update).
            DispatchQueue.main.async {
                let left = acceptingOffers[parsed.id, default: 1] - 1
                acceptingOffers[parsed.id] = left > 0 ? left : nil
                if authoritative != nil { joinProblems[parsed.id] = nil }
                OfferTrace.note(parsed.id, "acceptDone accepted=\(authoritative != nil) withheld=\(withheld.isSet) retry=\(mayRetry.withLock { $0 }) declined=\(declinedShareIDs.contains(parsed.id))")
                switch UnansweredOffers.outcome(entry: UnansweredOffers.get(parsed.id), createdHere: createdHere,
                                                accepted: authoritative != nil, joinedNow: joinedFresh.isSet,
                                                settled: gone.isSet || followed.isSet || askedToJoin.isSet,
                                                withheld: withheld.isSet) {
                case .markJoined: UnansweredOffers.markJoined(parsed.id)
                case .remove: UnansweredOffers.remove(parsed.id)
                case .keep: break
                }
                if UnansweredOffers.acceptAnswersOffer(accepted: authoritative != nil, offerShown: offerShown) {
                    UnansweredOffers.remove(parsed.id)
                }
                // Not Now (or a swipe) while this accept couldn't reach iCloud: settled
                // now, since no link will come to settle it by (audit 2026-12-20).
                if authoritative == nil, declinedShareIDs.contains(parsed.id), acceptingOffers[parsed.id] == nil,
                   CloudLinkStore.get(timerID: parsed.id) == nil {
                    settleUnlinkedDecline(parsed.id)
                }
                sharedReloads += 1
            }
            if authoritative != nil { DispatchQueue.main.async { setAcceptRetry(parsed.id, link: nil) } }
            guard let authoritative else {
                DispatchQueue.main.async {
                    // Not let in: asking to join is offered, nothing to retry. Declined
                    // before it joined: nothing to retry or tell either.
                    if askedToJoin.isSet || withheld.isSet { return setAcceptRetry(parsed.id, link: nil) }
                    // A share that's gone (stopped, deleted for everyone) never joins: the
                    // copy stays a copy, free to share and sync (cross-check of M6). Said
                    // so: the sheet offered it as if live, and an added copy waiting to
                    // join just stopped waiting (deeper audit P2, P6).
                    guard mayRetry.withLock({ $0 }) else {
                        setAcceptRetry(parsed.id, link: nil)
                        let problem = Self.joinProblem(followedElsewhere: followed.isSet, shareGone: gone.isSet)
                        if incomingPayload?.id == parsed.id {
                            joinProblems[parsed.id] = problem
                        } else if problem == .alreadyYours {
                            showSharingNote(String(localized: "This timer is already on this phone, so this link can't join it."))
                        } else if TimerStore.loadAll().contains(where: { $0.id == parsed.id }),
                                  CloudLinkStore.get(timerID: parsed.id) == nil {
                            showSharingNote(problem == .gone
                                ? String(localized: "“\(parsed.label)” is no longer shared with you.")
                                : String(localized: "“\(parsed.label)” couldn't join the shared timer. It stays your own copy."))
                        }
                        return
                    }
                    // Couldn't reach iCloud (a link already followed elsewhere refuses
                    // with a CloudLink in place, never retried): try again on the next
                    // foreground, and don't upload a copy as this person's own timer
                    // meanwhile (it then could never join).
                    if CloudLinkStore.get(timerID: parsed.id) == nil {
                        setAcceptRetry(parsed.id, link: url)
                        if incomingPayload?.id == parsed.id {
                            joinProblems[parsed.id] = .waiting
                            // Signed out says so (it isn't a connection problem; P7).
                            Task { @MainActor in
                                if await ShareInvites.iCloudProblem() == .noAccount, incomingPayload?.id == parsed.id {
                                    joinProblems[parsed.id] = .signedOut
                                }
                            }
                        }
                        return
                    }
                }
                return
            }
            DispatchQueue.main.async {
                if declinedShareIDs.contains(authoritative.id) {
                    // Not Now was tapped while the accept was still in flight.
                    leaveDeclinedShares()
                    return
                }
                if incomingPayload?.id == authoritative.id {
                    // Still showing the add-confirmation sheet for this timer — upgrade
                    // it to the authoritative cloud state before the user taps Add.
                    incomingPayload = authoritative
                } else if !TimerStore.loadAll().contains(where: { $0.id == authoritative.id }),
                          !timers.contains(where: { $0.id == authoritative.id }) {
                    // Added, then removed before the accept landed: the removal found no
                    // link to leave, and this accept just set one — the next pull would
                    // bring the timer back. Leave now (or, with Undo still offered, mark
                    // it left as `delete` would have).
                    guard let link = CloudLinkStore.get(timerID: authoritative.id) else { return }
                    if link.isOwner {
                        // This person's own record: forget the link only, never delete it
                        // (a pending Undo's `pushDelete` would delete it for everyone).
                        CloudLinkStore.remove(timerID: authoritative.id)
                        CloudSyncController.SyncBase.remove(timerID: authoritative.id)
                    } else if hiddenOffers.remove(authoritative.id) != nil {
                        // An offer settled as hidden before this accept landed: hidden
                        // again, never left (audit 2026-12-20; a swipe or a replaced sheet
                        // left the share).
                        CloudSyncController.pushDelete(id: authoritative.id, leavingShare: false)
                    } else if undoableDeletion?.id == authoritative.id {
                        CloudLinkStore.markLeft(timerID: authoritative.id)
                        CloudLinkStore.setUndoPending(timerID: authoritative.id, true)
                    } else {
                        CloudSyncController.pushDelete(id: authoritative.id)
                    }
                } else if let local = timers.first(where: { $0.id == authoritative.id }) {
                    // Already added (e.g. re-tapping the link after accepting once, or
                    // the sender re-opening their own link) — refresh in place instead of
                    // resurfacing a sheet that's already been dismissed. A change made here
                    // while the accept was in flight (it couldn't push: no CloudLink yet)
                    // is newer than the record — keep it and push it now instead. Joining,
                    // one from before the accept (a private copy) loses to the shared timer.
                    if local.keepsChangeMadeDuringAccept(over: authoritative, acceptStarted: acceptStarted, wasOnShare: wasOnShare) {
                        CloudSyncController.pushUp(local, action: "updated")
                        return
                    }
                    TimerStore.save(authoritative)
                    armAlerts(for: authoritative)
                    if let index = timers.firstIndex(where: { $0.id == authoritative.id }) { timers[index] = authoritative }
                    WatchSyncController.pushCurrentState()
                    // An open detail screen holds its own copy — tell it (same as the
                    // foreground reload and pullCloudChanges).
                    NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                }
            }
        }
    }

    /// What the armed alert depends on — a difference means it's out of date.
    /// A sequence changed while the app was away (Messages pause/extend/cancel, a copy
    /// the notification service saved) — compared at the same projection; finished ones
    /// count too, so a cancel tears the pre-armed window down. Pure, unit-tested.
    static func sequenceNeedsRearm(before: TimerPayload?, now payload: TimerPayload) -> Bool {
        guard payload.recurrence == nil, payload.sequence != nil else { return false }
        guard let before else { return true }
        return alertShape(before.advancedSequence()) != alertShape(payload)
    }

    /// Every sequence and repeating countdown re-derived to its current phase or
    /// occurrence (onAppear and the foreground handler, before `reconcileRepeat`), plus
    /// the copies that moved, in list order, for the caller to save (and, on returning
    /// to the foreground, re-arm). Plain timers are never touched. Pure, unit-tested.
    static func rederivedSequences(_ timers: [TimerPayload], at date: Date = Date()) -> (timers: [TimerPayload], moved: [TimerPayload]) {
        var timers = timers
        var moved: [TimerPayload] = []
        for index in timers.indices where timers[index].sequence != nil || timers[index].recurrence != nil
            || timers[index].celebration?.floating == true {
            let advanced = timers[index].advancedSequence(at: date)
            // The loop too: a one-phase sequence that runs out keeps its end and phase,
            // and was never saved finished (alarms audit #1).
            if advanced.endDate != timers[index].endDate || advanced.sequence?.phaseIndex != timers[index].sequence?.phaseIndex
                || advanced.sequence?.loopIndex != timers[index].sequence?.loopIndex {
                timers[index] = advanced
                moved.append(advanced)
            }
        }
        return (timers, moved)
    }

    /// A known timer changed from outside needs its alerts re-armed: the foreground's
    /// rule (an unfinished plain or repeating one whose alert shape moved, or a sequence
    /// by `sequenceNeedsRearm`), compared at the same projection. Never a finished plain
    /// timer: re-arming it cancels the alert ringing for it. Pure (deeper audit G1).
    static func rearmsOnOutsideChange(old: TimerPayload, new: TimerPayload, at date: Date = Date()) -> Bool {
        let now = new.advancedSequence(at: date)
        if new.sequence != nil, new.recurrence == nil { return sequenceNeedsRearm(before: old, now: now) }
        guard !now.isExpired, !now.isPending(at: date) else { return false }
        return alertShape(old.advancedSequence(at: date)) != alertShape(now)
    }

    private static func alertShape(_ payload: TimerPayload) -> String {
        "\(payload.endDate.timeIntervalSince1970)|\(payload.pausedRemaining ?? -1)|\(payload.alarmEnabled)|\(payload.vibrationEnabled)|\(payload.label)"
            + "|\(payload.sequence?.phaseIndex ?? -1)|\(payload.sequence?.loopIndex ?? -1)"
            // Repeat changed in Messages' Edit (the finish unmoved): the next occurrence's
            // alarm must go, or come.
            + "|\(payload.recurrence.map { "\($0.frequency.rawValue)\($0.month)/\($0.day)/\($0.weekday ?? 0)" } ?? "-")"
    }

    /// Applies remote changes pulled from CloudKit through the same local mutation
    /// sequence every other surface uses, then folds the results into the visible list.
    private func pullCloudChanges() {
        // Not in the unit/device test host: on the owner's phone it shares the App Group
        // with the real app, and a test build may use the other iCloud environment — its
        // pull wrote that environment's change tokens over the real app's.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        CloudSyncController.retryPendingDeletes()
        CloudSyncController.retryOwedPushes()
        CloudSyncController.pullChanges { updated, deletedIDs in
            // Called on main. Saved right here, in the same turn the pull wrote the sync
            // bases — a hop first left a tap in between pushing old values as edits.
            MainActor.assumeIsolated {
                TimerStore.save(contentsOf: updated)
                for payload in updated {
                    // Before the reassign below: it reads the old (finished) copy.
                    if !payload.isFinished { stopInAppAlertIfRinging(for: payload.id, stored: payload) }
                    ringing.check(payload.id, stored: payload)
                    armAlerts(for: payload)
                    if let index = timers.firstIndex(where: { $0.id == payload.id }) {
                        timers[index] = payload
                    } else {
                        timers.append(payload)
                    }
                }
                for id in deletedIDs {
                    stopInAppAlertIfRinging(for: id, stored: nil)
                    TimerArming.removeDeleted(id: id)
                    timers.removeAll { $0.id == id }
                }
                tellGoneShares()
                // Same reason as the scenePhase post: refresh an open detail screen.
                if !updated.isEmpty || !deletedIDs.isEmpty {
                    NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                }
                // Unconditional, not gated on updated/deletedIDs being non-empty — this
                // is also where the scenePhase handler's TimerStore.loadAll() re-read
                // (Siri-intent/Messages-extension mutations made while backgrounded)
                // needs to reach the watch, and that path has no CloudKit delta at all.
                WatchSyncController.pushCurrentState()
            }
        }
    }
}

/// A list card that ticks by itself, so the list around it (sections, swipe actions,
/// context menus) isn't rebuilt every second. Paused and finished cards don't change
/// from second to second; they redraw once a minute (and whenever the list hands them
/// a new payload).
struct LiveSkyCard: View {
    let payload: TimerPayload
    var tags: [String] = []

    var body: some View {
        // Overtime (a finished timer's "+2:13") still ticks every second for its hour.
        TimelineView(.periodic(from: .now, by: payload.isPaused || (payload.isFinished && payload.overtime() == nil) ? 60 : 1)) { context in
            SkyCard(payload: payload, date: context.date, tags: tags, photo: TimerPhotos.image(for: payload.id))
        }
    }
}

/// N5: the tag filter row above the list — All, then this phone's tags. Long-press a
/// tag to rename or delete it. Own view: ContentView.body is at the type-checker limit.
private struct TagFilterBar: View {
    let tags: [TimerTag]
    @Binding var selection: String?
    let onRename: (TimerTag, String) -> Void
    let onDelete: (TimerTag) -> Void
    @State private var renaming: TimerTag?
    @State private var renameText = ""
    @State private var deleting: TimerTag?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), on: selection == nil) { selection = nil }
                ForEach(tags) { tag in
                    chip(tag.name, on: selection == tag.id) { selection = selection == tag.id ? nil : tag.id }
                        .contextMenu {
                            Button { renameText = tag.name; renaming = tag } label: { Label("Rename…", systemImage: "pencil") }
                            Button(role: .destructive) { deleting = tag } label: { Label("Delete Tag", systemImage: "trash") }
                        }
                }
            }
            }
            .padding(.horizontal, 4)
        }
        .accessibilityIdentifier("tagFilterBar")
        .alert("Rename Tag", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") { if let tag = renaming { onRename(tag, renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(String(localized: "Delete this tag?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete Tag", role: .destructive) { if let tag = deleting { onDelete(tag) }; deleting = nil }
        } message: {
            Text("Timers keep running; they just lose this tag.")
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .foregroundStyle(on ? GlassRoom.ink : .white)
                .contentShape(Capsule())
                // G1: the chosen tag white glass, the others clear glass.
                .glassEffect(on ? .regular.tint(.white.opacity(0.92)).interactive() : .regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The iPhone's tabs (Glass Room). Mine is everything on this phone.
/// G13: the iPad sidebar — the app's name and an orange +, the three tabs with
/// counts, this phone's tags (a tap filters Mine; long-press to rename or delete),
/// and Settings at the foot. The system's sidebar list (owner, 2026-12-18: native,
/// not a painted copy): its glass, selection, badges and keyboard focus.
private struct GlassSidebar<NewMenu: View>: View {
    @Binding var selection: AppTab
    @Binding var tagFilter: String?
    let tags: [TimerTag]
    let mineCount: Int
    let sharedCount: Int
    let tagCount: (String) -> Int
    let onSettings: () -> Void
    let onPicked: () -> Void
    let onRename: (TimerTag, String) -> Void
    let onDelete: (TimerTag) -> Void
    @Binding var showingNew: Bool
    @ViewBuilder var newMenu: () -> NewMenu
    @State private var renaming: TimerTag?
    @State private var renameText = ""
    @State private var deleting: TimerTag?

    enum Item: Hashable { case tab(AppTab), tag(String) }

    private var listSelection: Binding<Item?> {
        Binding(get: {
            if selection == .mine, let tagFilter { return .tag(tagFilter) }
            return .tab(selection)
        }, set: { item in
            switch item {
            case .tab(let tab)?: selection = tab; tagFilter = nil
            case .tag(let id)?: selection = .mine; tagFilter = id
            case nil: return
            }
            onPicked()
        })
    }

    var body: some View {
        List(selection: listSelection) {
            Section {
                row(.mine, "Mine", "timer", count: mineCount)
                row(.shared, "Shared", "person.2", count: sharedCount)
                row(.history, "History", "clock.arrow.circlepath", count: nil)
            }
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags) { tag in
                        Label { Text(verbatim: tag.name) } icon: { Image(systemName: "tag") }
                            .badge(tagCount(tag.id))
                            .tag(Item.tag(tag.id))
                            .accessibilityIdentifier("sidebarTag-" + tag.name)
                            .contextMenu {
                                Button { renameText = tag.name; renaming = tag } label: { Label("Rename…", systemImage: "pencil") }
                                Button(role: .destructive) { deleting = tag } label: { Label("Delete Tag", systemImage: "trash") }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .tint(GlassRoom.emberDeep)
        .navigationTitle(Text("Timer"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // G13's filled ember circle.
                Button { showingNew = true } label: { Image(systemName: "plus").fontWeight(.semibold) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .tint(GlassRoom.ember)
                    .accessibilityLabel("New")
                    .accessibilityIdentifier("newButton")
                    .popover(isPresented: $showingNew) { newMenu() }
            }
            ToolbarItem(placement: .bottomBar) {
                // G13 names it: a bar shows a Label's icon alone, so both are drawn.
                Button(action: onSettings) {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                        Text("Settings")
                    }
                }
                .accessibilityIdentifier("settingsButton")
            }
        }
        .alert("Rename Tag", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") { if let tag = renaming { onRename(tag, renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(String(localized: "Delete this tag?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete Tag", role: .destructive) { if let tag = deleting { onDelete(tag) }; deleting = nil }
        }
    }

    private func row(_ tab: AppTab, _ title: LocalizedStringKey, _ symbol: String, count: Int?) -> some View {
        Label(title, systemImage: symbol)
            .badge(count ?? 0)
            .tag(Item.tab(tab))
            .accessibilityIdentifier("tab-\(tab)")
    }
}

enum AppTab: Hashable {
    case mine, shared, history
    /// iPhone's "+": the system bar's detached trailing slot. Never a selection —
    /// `ContentView.tabSelection` turns a tap on it into the New panel.
    case new
}

/// The zoom from a Mine card into its timer screen (iPhone). iPad selects into the
/// detail column instead, and Reduce Motion keeps the plain push.
private struct CardZoomDestination: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

/// What "+" asked the New Timer sheet for.
/// Which plan's screen is open (a presentation's input rides in its item).
struct ReadyPlanRequest: Identifiable { let id: String }

struct NewTimerRequest: Identifiable {
    let id = UUID()
    let kind: TimerKind
    let fromCalendar: Bool
    /// The typing bar's reading, to change before starting (1.0.18).
    var prefill: QuickEntry? = nil
}

/// The Ask to Join sheet's item: the request and the timer it's for.
struct AskToJoinRequest: Identifiable {
    let request: CloudSyncController.AccessRequestNeeded
    let preview: TimerPayload?
    var id: String { request.id }
}

/// A flag set from another thread (CloudKit callbacks), read on the main actor.
final class OnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
