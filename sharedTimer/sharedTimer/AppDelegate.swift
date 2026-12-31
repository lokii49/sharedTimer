//
//  AppDelegate.swift
//  sharedTimer
//
//  Exists to receive silent CloudKit push (see CloudSyncController) and apply the
//  resulting changes through the same TimerStore/NotificationScheduler/
//  LiveActivityController call sequence every other mutation path already uses.
//  Plugged into the otherwise pure-SwiftUI app lifecycle via
//  `@UIApplicationDelegateAdaptor` in sharedTimerApp.swift. Share ACCEPTANCE happens via
//  our own universal link (CloudSyncController.acceptShare), not via
//  `userDidAcceptCloudKitShareWith` — that's still true and still doesn't need a scene
//  delegate. `configurationForConnecting` below exists for a different reason: Home
//  Screen Quick Action taps (see SceneDelegate.swift) are only ever delivered to a
//  UIWindowSceneDelegate once an app has adopted scenes — there's no non-scene fallback.
//

import CloudKit
import UIKit
import UserNotifications

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Someone joined, left or asked to join one of this person's own shares.
        CloudSyncController.ownerShareChanged = { ShareInvites.ownerShareChanged($0) }
        CloudSyncController.declinesJoin = { ShareInvites.PendingRequests.stoppedWaitingRecently(timerID: $0) }
        CloudSyncController.accountChanged = {
            ShareInvites.PendingRequests.removeAll()
            ShareInvites.OwnICloudName.forget()
        }
        LiveActivityController.ringingPhasesHaveAlarmKitCard = { AlarmController.ringingPhasesGetAlarmKitCard }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SeedHistory") { TimerHistory.seedForScreenshots() }
        // N13 UI test: a bright "beach" photo for one timer (the system picker can't be
        // driven by tests). `-SeedPhoto <timer id>`.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedPhoto"), i + 1 < ProcessInfo.processInfo.arguments.count {
            TimerPhotos.seedForScreenshots(timerID: ProcessInfo.processInfo.arguments[i + 1])
        }
        // View-only share sheet UI test: an owner share iCloud can't reach (the simulator
        // has no account). `-SeedShare <timer id> viewonly` marks it confirmed view only;
        // `-SeedShare <timer id> unknown` leaves only a cached live URL.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedShare"), i + 2 < ProcessInfo.processInfo.arguments.count {
            let id = ProcessInfo.processInfo.arguments[i + 1]
            CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName,
                                         isOwner: true, shareRecordName: "seeded-share-\(id)"))
            CloudLinkStore.setShareURL(URL(string: "https://www.icloud.com/share/seeded"), timerID: id)
            CloudLinkStore.setShareViewOnly(ProcessInfo.processInfo.arguments[i + 2] == "viewonly", timerID: id)
        }
        // Leave toast UI test: `-SeedJoined <timer id>` links it as a timer shared with this
        // person (a participant link; iCloud is never reached, so removing it can't leave).
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedJoined"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let id = ProcessInfo.processInfo.arguments[i + 1]
            CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: "_seeded-owner",
                                         isOwner: false, shareRecordName: "seeded-share-\(id)"))
            ShareInviteMemoryStore.update(id) { $0.ownerName = "Sam" }
        }
        // E3 UI test: `-SeedWaiting <timer id> <label> <owner>` stores a request to join
        // this phone is waiting on (its share link never resolves: the retry fails quietly).
        // The id must start with "waiting-seed"; without the flag a seed a failed test left
        // behind is removed (it lives two weeks).
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedWaiting"), i + 3 < ProcessInfo.processInfo.arguments.count {
            let a = ProcessInfo.processInfo.arguments
            ShareInvites.PendingRequests.set(.init(shareURL: URL(string: "https://www.icloud.com/share/seeded-waiting")!, label: a[i + 2],
                                                   ownerName: a[i + 3], askedAt: Date()), timerID: a[i + 1])
        } else {
            for id in ShareInvites.PendingRequests.all().keys where id.hasPrefix("waiting-seed") {
                ShareInvites.PendingRequests.set(nil, timerID: id)
            }
        }
        // Pick 5 UI test: `-SeedJoining <label>` stores a copy whose live link waits for
        // iCloud (an accept retry, no link). Without the flag a seed left behind is removed.
        for payload in TimerStore.loadAll() where payload.id.hasPrefix("joining-seed") {
            TimerStore.delete(id: payload.id)
            CloudLinkStore.setAcceptRetry(timerID: payload.id, link: nil)
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedJoining"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let payload = TimerPayload(id: "joining-seed-" + UUID().uuidString, label: ProcessInfo.processInfo.arguments[i + 1],
                                       endDate: Date().addingTimeInterval(1800), duration: 1800, kind: .timer)
            TimerStore.save(payload)
            CloudLinkStore.setAcceptRetry(timerID: payload.id, link: URL(string: payload.url().absoluteString + "&ckshare=seeded"))
        }
        // E4 UI test: `-SeedGoneShare <label>` as if a pull had just removed a timer
        // shared with this person.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedGoneShare"), i + 1 < ProcessInfo.processInfo.arguments.count {
            CloudLinkStore.noteGoneShares(["seeded-gone": ProcessInfo.processInfo.arguments[i + 1]])
        }
        // Celebration UI test: `-SeedCelebration <seconds>` stores a New Year celebration
        // (made by "Sam") that reaches zero that many seconds after launch. No year in its
        // message: the store slides are shot from it and stay up for months.
        // Without the flag, a seed a failed test left behind is removed: unacknowledged,
        // it would open every later test under its moment.
        if !ProcessInfo.processInfo.arguments.contains("-SeedCelebration") {
            for old in TimerStore.loadAll() where old.id.hasPrefix("celebration-seed") && !TimerStore.isFinishAcknowledged(id: old.id) {
                TimerStore.delete(id: old.id)
            }
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedCelebration"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let seconds = Double(ProcessInfo.processInfo.arguments[i + 1]) ?? 8
            var seeded = TimerPayload.composeCelebration(label: "New Year", target: Date().addingTimeInterval(seconds),
                                                         message: "Happy New Year!", emoji: ["🎆", "🥂", "✨"], effect: .confetti,
                                                         floating: false, yearly: false, alarmEnabled: false, from: "Sam")
            // A fresh id each launch: the previous test's process, still dying, can
            // save its copy of an old seed id after this one is written.
            for old in TimerStore.loadAll() where old.id.hasPrefix("celebration-seed") { TimerStore.delete(id: old.id) }
            seeded = TimerPayload(id: "celebration-seed-\(UUID().uuidString)", label: seeded.label, endDate: seeded.endDate, duration: seeded.duration,
                                  kind: .countdown, alarmEnabled: false, vibrationEnabled: false, updatedAt: Date())
                .withCelebration(seeded.celebration)
            TimerStore.save(seeded)
        }
        // Detail screen (G8): `-SeedReadOnly <timer id>` makes a joined timer view only.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedReadOnly"), i + 1 < ProcessInfo.processInfo.arguments.count {
            TimerStore.setReadOnly(id: ProcessInfo.processInfo.arguments[i + 1], true)
        }
        // Shared tab UI test: `-SeedLastChange <timer id> <updatedAt seconds> <name> <verb>`
        // writes the sync base a pull would have, for a stored copy carrying that stamp.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedLastChange"), i + 4 < ProcessInfo.processInfo.arguments.count {
            let args = ProcessInfo.processInfo.arguments
            let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: args[i + 1]))
            record["updatedAt"] = Date(timeIntervalSince1970: Double(args[i + 2]) ?? 0) as CKRecordValue
            record["lastActorName"] = args[i + 3] as CKRecordValue
            record["lastAction"] = args[i + 4] as CKRecordValue
            CloudSyncController.SyncBase.store(record, timerID: args[i + 1])
        }
        // Screen checks: `-ForceInviteOutcome notOwner|everyoneShare|off` (see sendInvite).
        // Absent, it's cleared: a forced outcome left by one run (it lives in the App
        // Group) changed every later Send.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-ForceInviteOutcome"), i + 1 < ProcessInfo.processInfo.arguments.count {
            UserDefaults(suiteName: "group.com.lokesh.sharedTimer")?.set(ProcessInfo.processInfo.arguments[i + 1], forKey: ShareInvites.forcedInviteOutcomeKey)
        } else {
            UserDefaults(suiteName: "group.com.lokesh.sharedTimer")?.removeObject(forKey: ShareInvites.forcedInviteOutcomeKey)
        }
        // People UI test: `-SeedPeople <timer id> people|everyone` answers ShareInvites.load
        // with a fixed list (the simulator has no iCloud account). Changes still fail.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedPeople"), i + 2 < ProcessInfo.processInfo.arguments.count {
            let id = ProcessInfo.processInfo.arguments[i + 1]
            CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName,
                                         isOwner: true, shareRecordName: "seeded-share-\(id)"))
            ShareInvites.seeded[id] = ProcessInfo.processInfo.arguments[i + 2] == "everyone"
                ? .everyone(access: .canChange, joined: 3, url: URL(string: "https://www.icloud.com/share/seeded"))
                : .invites([
                    .init(id: "own", name: "Jordan", label: nil, status: .owner, access: nil),
                    .init(id: "s", name: "Sam", label: nil, status: .opened, access: .viewOnly),
                    .init(id: "a", name: "Alex", label: nil, status: .opened, access: .canChange),
                    .init(id: "g", name: nil, label: "Grandma", status: .notOpened, access: .viewOnly),
                    .init(id: "l", name: "Lee", label: nil, status: .letIn, access: .viewOnly),
                    .init(id: "j", name: "Jo", label: nil, status: .removed, access: nil),
                    .init(id: "request:r", name: "Rita", label: nil, status: .asked, access: nil)
                ])
            // What People's load would have remembered, for the Shared tab.
            let summary: PeopleSummary
            if case .invites(let people)? = ShareInvites.seeded[id] { summary = ShareInvites.summary(of: people) } else { summary = PeopleSummary(joined: 3) }
            ShareInviteMemoryStore.update(id) { $0.summary = summary }
        }
        #endif
        #if DEBUG
        // Ready at device test: `-SeedReadyPlan <seconds>` stores a one-item plan whose
        // start alarm rings that many seconds after launch. A seed left behind goes, with
        // the timer its Start made and every alarm of both, on a launch with this flag or
        // `-ClearReadyPlanSeeds` (never on a plain launch: a tap on a seed's notification
        // launches without arguments, and must find its plan).
        let arguments = ProcessInfo.processInfo.arguments
        let clearsSeeds = arguments.contains("-SeedReadyPlan") || arguments.contains("-ClearReadyPlanSeeds")
        let seededPlans = clearsSeeds ? ReadyPlanStore.all().filter { $0.id.hasPrefix("plan-seed") } : []
        if clearsSeeds { NSLog("ReadyPlan seed: clearing %ld", seededPlans.count) }
        for plan in seededPlans {
            ReadyPlanStore.delete(id: plan.id)
            ReadyPlanNotifications.cancel(plan)
            Task { await AlarmController.cancelPlanStarts(planID: plan.id, itemIDs: plan.items.map(\.id)) }
            for item in plan.items {
                AlarmController.clear(id: item.timerID)
                TimerStore.delete(id: item.timerID)
            }
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-SeedReadyPlan"), i + 1 < ProcessInfo.processInfo.arguments.count,
           let seconds = Double(ProcessInfo.processInfo.arguments[i + 1]) {
            let item = ReadyPlan.Item(label: "Potatoes test", duration: 120)
            let plan = ReadyPlan(id: "plan-seed-" + UUID().uuidString, name: "Dinner test",
                                 readyAt: Date().addingTimeInterval(seconds + item.duration), items: [item])
            ReadyPlanStore.save(plan)
            // As making a plan does: an alarm where AlarmKit takes one, else the
            // notification with Start (the simulator's path).
            Task {
                let result = await AlarmController.armPlanStarts(plan)
                await ReadyPlanNotifications.schedule(plan, skipping: result.covered)
                NSLog("ReadyPlan seed: %@ · stored %ld", result.description, ReadyPlanStore.all().count)
            }
        }
        #endif
        // N15: a push whose change lost to a newer one elsewhere put the server's copy in
        // the store — arm to it before that push (and any intent awaiting it) returns.
        CloudSyncController.rearmAdopted = { payload in
            // The stored copy as of now: a change stored while an earlier arm ran wins
            // (deeper audit G2), and a timer deleted meanwhile arms nothing.
            await TimerArming.armIfStillStored(id: payload.id)
            await MainActor.run {
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                WatchSyncController.pushCurrentState()
            }
        }
        application.registerForRemoteNotifications()
        CloudSyncController.registerSubscriptionsIfNeeded()
        // Switched Apple ID while running: reset what belonged to the old account and
        // register the new account's subscriptions (CloudSyncController.checkAccount).
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            CloudSyncController.registerSubscriptionsIfNeeded()
        }
        // The notification service stored pulled copies while this app may be in front:
        // reload the list and any open detail (a tap on the old copy pushed old values
        // back). A Darwin observer can't capture context, hence the plain callback.
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                WatchSyncController.pushCurrentState()
            }
        }, CloudSyncController.storeChangedDarwinName as CFString, nil, .deliverImmediately)
        WatchSyncController.activate()
        TimerSpotlightIndex.shared.start()
        // After Spotlight: chains onto the same TimerStore.didPersist hook. Not in the
        // unit/device test host: its fixtures (finished timers) landed in the owner's
        // real History on every device run.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            TimerHistory.start()
        }
        // Existing timers need AlarmKit right away; a fresh install is asked in context
        // instead, when its first ringing timer is scheduled (`ensureAuthorized`), rather
        // than by a cold prompt before it has made anything.
        if !TimerStore.loadAll().isEmpty {
            AlarmController.requestAuthorizationIfNeeded()
        }
        registerNotificationCategories()
        UNUserNotificationCenter.current().delegate = self
        BackgroundRefresh.register()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        // Confirm this is actually a CloudKit notification before doing any work — a
        // defensive check, not currently load-bearing (this app has no other push source).
        guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil else {
            completionHandler(.noData)
            return
        }
        // Not in the unit/device test host, like ContentView's pull: on a test phone it
        // shares the App Group with the real app, and its pull wrote bases and tokens
        // (and could apply deletions) in the middle of a two-phone run.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            completionHandler(.noData)
            return
        }

        // A push that failed (Messages, the Lock Screen, the Watch) waited for the list
        // to open, while every pull skipped that timer for up to a day (sync audit #3).
        CloudSyncController.retryOwedPushes()
        // A Repeat on an alert while Timer was closed reaches everyone now (G3).
        AlarmController.foldPanelRepeats()
        CloudSyncController.pullChanges { updated, deletedIDs in
            // Stored in the same main-thread turn the pull wrote the sync bases (a Task
            // hop first left a gap where a tap pushed old values as edits).
            TimerStore.save(contentsOf: updated)
            // Tell an open list/detail now, not after every alarm is re-armed (seconds):
            // a tap in that gap acted on the old copy, and with the new base already
            // written its push sent the old values back as this phone's edits.
            if !updated.isEmpty { NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil) }
            // iOS may suspend the app as soon as `completionHandler` runs, so every
            // alarm/notification change is awaited before it — a fire-and-forget
            // reschedule left a locked recipient's alarm at the old time.
            Task { @MainActor in
                // Deletions first: the change tokens are already saved, so one cut off
                // by iOS after the arming below kept its link and alarms for good (sync
                // audit #4). Each is quick; arming can take seconds.
                for id in deletedIDs { await TimerArming.removeDeletedAwaiting(id: id) }
                // Deleted in the same pull: never armed again after its removal.
                for payload in updated where !deletedIDs.contains(payload.id) {
                    // Same arming sequence as ContentView.armAlerts: AlarmKit alarm when
                    // either toggle is on (either kind), local notification only when both
                    // are off, and the custom Live Activity only for that both-off case
                    // (AlarmKit runs its own whenever it owns the alert).
                    // The stored copy as of now, not the pulled one: arming the timers
                    // before it took seconds, and a Lock Screen pause stored meanwhile
                    // was re-armed as running (deeper audit G2).
                    await TimerArming.armIfStillStored(id: payload.id)
                }
                if !updated.isEmpty || !deletedIDs.isEmpty {
                    WatchSyncController.pushCurrentState()
                    NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                }
                // Who-did-what is the notification service extension's job now (the
                // visible CloudKit alert it rewrites); a second, app-posted "extended"
                // notice here duplicated it.
                completionHandler(updated.isEmpty && deletedIDs.isEmpty ? .noData : .newData)
            }
        }
    }

    // MARK: - Vibration-only finish notification actions

    /// Lock-screen "Repeat"/"Stop" for a vibration-only finish notification (alarm off
    /// — see `NotificationScheduler.vibrationFinishCategoryID`), the closest available
    /// parity with AlarmKit's panel for a payload AlarmKit never touches (AlarmKit only
    /// handles the alarm-on case). Neither action takes `.foreground` — both process
    /// silently without opening the app, which is the point.
    private func registerNotificationCategories() {
        let repeatAction = UNNotificationAction(identifier: "REPEAT_ACTION", title: String(localized: "Repeat"), options: [])
        let stopAction = UNNotificationAction(identifier: "STOP_ACTION", title: String(localized: "Stop"), options: [])
        let vibrationFinishCategory = UNNotificationCategory(
            identifier: NotificationScheduler.vibrationFinishCategoryID,
            actions: [stopAction, repeatAction],
            intentIdentifiers: [],
            options: []
        )
        let vibrationFinishStopOnlyCategory = UNNotificationCategory(
            identifier: NotificationScheduler.vibrationFinishStopOnlyCategoryID,
            actions: [stopAction],
            intentIdentifiers: [],
            options: []
        )
        // Someone asked to join a per-person share: answer from the alert. Approving
        // opens nothing; Don't Allow is destructive.
        let accessRequestCategory = UNNotificationCategory(
            identifier: NotificationScheduler.accessRequestCategoryID,
            actions: [
                UNNotificationAction(identifier: "ACCESS_VIEW", title: String(localized: "Let Them View"), options: [.authenticationRequired]),
                UNNotificationAction(identifier: "ACCESS_CHANGE", title: String(localized: "Let Them Make Changes"), options: [.authenticationRequired]),
                UNNotificationAction(identifier: "ACCESS_DENY", title: String(localized: "Don't Allow"), options: [.destructive, .authenticationRequired])
            ],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([vibrationFinishCategory, vibrationFinishStopOnlyCategory, accessRequestCategory,
                                                                    ReadyPlanNotifications.category])
    }

    /// Without this, a notification delivered while the app is foregrounded shows
    /// nothing at all (the system default). That silence is right for a finish
    /// notification and for CloudKit's change alert — the in-app UI already shows both —
    /// so only the Control Center start confirmation, join requests and a loud finish
    /// that fell back from AlarmKit (`presentsFallbackFinishInFront`) get a banner.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.categoryIdentifier == LiveActivityActions.startedCategoryID
            || notification.request.content.categoryIdentifier == NotificationScheduler.accessRequestCategoryID
            || notification.request.content.categoryIdentifier == ReadyPlanNotifications.categoryID {
            completionHandler([.banner, .list, .sound])
        } else if AlarmController.presentsFallbackFinishInFront(userInfo: notification.request.content.userInfo) {
            // A loud finish that fell back from AlarmKit: nothing else sounds it here.
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = (response.notification.request.content.userInfo["timerID"] as? String) ?? response.notification.request.identifier
        if response.notification.request.content.userInfo["openPeople"] as? Bool == true {
            ShareInvites.openPeopleFor = id
            DispatchQueue.main.async { NotificationCenter.default.post(name: ShareInvites.openPeopleRequested, object: id) }
            return completionHandler()
        }
        // Ready at's start when alarms aren't allowed: Start makes the item's timer; a
        // tap opens the plan.
        if response.notification.request.content.categoryIdentifier == ReadyPlanNotifications.categoryID {
            let info = response.notification.request.content.userInfo
            guard let planID = info["planID"] as? String, let itemID = info["itemID"] as? String else { return completionHandler() }
            if response.actionIdentifier == ReadyPlanNotifications.startAction {
                Task {
                    await LiveActivityActions.startPlanItem(planID: planID, itemID: itemID)
                    completionHandler()
                }
            } else {
                // Kept until the list opens it: on a cold launch the post comes before
                // anything listens.
                ReadyPlanStore.pendingOpenID = planID
                DispatchQueue.main.async { NotificationCenter.default.post(name: ReadyPlanStore.openRequested, object: planID) }
                completionHandler()
            }
            return
        }
        if response.notification.request.content.categoryIdentifier == NotificationScheduler.accessRequestCategoryID {
            let requesterID = response.notification.request.content.userInfo["requesterID"] as? String ?? ""
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                // Tapped: open the timer's People list.
                ShareInvites.openPeopleFor = id
                DispatchQueue.main.async { NotificationCenter.default.post(name: ShareInvites.openPeopleRequested, object: id) }
                return completionHandler()
            }
            Task {
                await ShareInvites.answerFromAlert(timerID: id, requesterID: requesterID, action: response.actionIdentifier)
                completionHandler()
            }
            return
        }
        guard [NotificationScheduler.vibrationFinishCategoryID, NotificationScheduler.vibrationFinishStopOnlyCategoryID]
                .contains(response.notification.request.content.categoryIdentifier),
              let payload = TimerStore.loadAll().first(where: { $0.id == id }) else { return completionHandler() }

        switch response.actionIdentifier {
        case "STOP_ACTION":
            // Nothing is actively buzzing to interrupt — VibrationPlayer is
            // foreground-only, same as AlarmPlayer. "Stop" means "don't auto-buzz the
            // next time the app is opened/foregrounded for this finish."
            // A notification for a finish the timer has since moved past: nothing to stop.
            guard Self.stopAcknowledges(payload) else { return completionHandler() }
            TimerStore.acknowledgeFinish(id: id)
            // A finish the TV was sounding: drop the phone's backup alarm (+60 s) too.
            // The TV goes quiet on its own, about 6 s later (its frames run ahead).
            guard let rearm = Self.stopRearm(payload, heldForTV: AlarmController.isHeldForTV(id: id)) else { return completionHandler() }
            Task { @MainActor in
                await AlarmController.rescheduleAwaiting(for: rearm)
                completionHandler()
            }
        case "REPEAT_ACTION" where TimerStore.isReadOnly(id: id):
            // View-only share: Repeat would change it for everyone; just dismiss.
            completionHandler()
        case "REPEAT_ACTION" where !payload.advancedSequence().isFinished:
            // A stale notification for a timer that has since been repeated, extended
            // or resumed in the app must not restart it (same guard as the widget's
            // Repeat, `LiveActivityActions.repeatTimer`).
            completionHandler()
        case "REPEAT_ACTION":
            // Same mutation sequence as ContentView.repeatTimer()/armAlerts: repeat,
            // save, then TimerArming (AlarmKit if it's authorized by now, else the
            // notification fallback this category came from). Awaited before
            // `completionHandler`, which lets iOS suspend the app — same rule as the
            // push handler above.
            let updated = payload.repeated()
            TimerStore.save(updated)
            let push = CloudSyncController.reservePush(updated, action: "repeated")
            Task { @MainActor in
                await TimerArming.armAwaiting(updated)
                WatchSyncController.pushCurrentState()
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                await push.send()
                completionHandler()
            }
        default:
            completionHandler()
        }
    }

    /// Whether Stop on a buzz-only finish notification marks the finish stopped.
    /// Today every Stop did: one tapped on an old notification after the timer was
    /// repeated, extended or resumed marked the *next* finish stopped, so it never
    /// sounded in the app or on a TV (audit 2026-12-17, A5).
    /// A sequence phase or yearly occurrence that just ended is already advanced here;
    /// its stop mark would be cleared by the app's next save of the advance anyway.
    nonisolated static func stopAcknowledges(_ payload: TimerPayload, at date: Date = Date()) -> Bool {
        payload.advancedSequence(at: date).isExpired
    }

    /// The copy Stop on a buzz-only finish notification re-arms, or nil for none.
    /// The re-arm exists only to drop a TV hand-off's backup alarm (+60 s): the
    /// in-memory hold is gone when iOS relaunched the app for this action, hence the
    /// alarm-toggle fallback. The TV never sounds a sequence or a repeating countdown
    /// (`TVStream.soundsFinish`), and re-arming one here used the raw stored copy: when
    /// it still sat on an earlier, finished phase its window was empty, so every later
    /// phase's alert was cancelled and none planned again (audit 2026-12-17, A1).
    nonisolated static func stopRearm(_ payload: TimerPayload, heldForTV: Bool) -> TimerPayload? {
        guard payload.sequence == nil, payload.recurrence == nil else { return nil }
        guard heldForTV || payload.alarmEnabled else { return nil }
        return payload
    }
}
