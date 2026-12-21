//
//  NotificationService.swift
//  sharedTimerNotificationService
//
//  Runs when CloudKit's "A shared timer changed." alert arrives (see
//  CloudSyncController.registerSubscriptionsIfNeeded), even if the app was swiped away.
//  It peeks at the change (never moving a change token — the app's own pull must still
//  see it to re-arm AlarmKit), rewrites the banner ("Sam paused Pasta"), stores the new
//  state for the widgets/Messages, and moves this phone's quiet notification alerts.
//
//  It can't touch AlarmKit or Live Activities (iOS doesn't allow it in extensions):
//  those catch up when the app wakes, which this visible push makes far more likely.
//  Not a user mutation: no CloudKit push, no `updatedAt` stamp, no deletions.
//

import CloudKit
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    // The system may call serviceExtensionTimeWillExpire on another thread while a
    // CloudKit callback is still writing: every touch of these goes through `lock`.
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = request.content.mutableCopy() as? UNMutableNotificationContent
        content?.body = CloudSyncController.changeAlertText
        // A Focus with Timer's filter may mute these (N10). If this extension never gets
        // to run, the push arrives untagged and is shown, as before.
        content?.filterCriteria = NotificationScheduler.sharedUpdateCriteria
        lock.withLock {
            self.contentHandler = contentHandler
            self.content = content
        }
        guard CKNotification(fromRemoteNotificationDictionary: request.content.userInfo) != nil else { return deliver() }

        // Projected like the pulled copies (decode advances them to the current phase or
        // occurrence): a stored sequence that only the clock moved on is not a change.
        let prior = Dictionary(TimerStore.loadAll().map { ($0.id, $0.advancedSequence()) }, uniquingKeysWith: { first, _ in first })
        // Own records another device synced come in linked (not as unlinked copies whose
        // Delete or Pause never reached iCloud; 1.0.14, Messages audit #6).
        CloudSyncController.pullChanges(peek: true, linksOwnRecords: true) { [weak self] updated, _ in
            guard let self else { return }
            // Only what actually changed here. CloudKit keeps dates to the millisecond,
            // so compare with a tolerance — an echo of this phone's own change, or a
            // record already stored as is, is not news.
            // Every field the pulled record carries: the pull also wrote each copy's sync
            // base, so a change left unstored here (a toggle flipped within a second of
            // the last stamp) made the app's next tap push the old value back as an edit.
            // Saved only over the copy read before the pull (Y2): the app's own pull may
            // have stored a newer one meanwhile.
            let changed = updated.filter { payload in
                if let old = prior[payload.id], !CloudSyncController.pulledCopyDiffers(stored: old, pulled: payload) { return false }
                return TimerStore.save(payload, ifStillMatching: prior[payload.id])
            }
            // Delivering lets the system end this extension, so the moved notifications
            // must be handed over first (`scheduleAlert` cancels synchronously and adds
            // asynchronously).
            let scheduled = DispatchGroup()
            for payload in changed {
                // A paused or stopped timer's reminders must not fire. A moved finish
                // (an extend, a resume) re-plans them: with Timer swiped away nothing
                // else did, and "5 min left" fired at the old time (deeper audit G7).
                // The app re-plans the same ids the same way, so whichever runs last
                // leaves the same reminders.
                if payload.isPaused || payload.isExpired {
                    NotificationScheduler.cancelReminders(id: payload.id)
                } else {
                    scheduled.enter()
                    Task {
                        await TimerReminders.syncAwaiting(payload)
                        scheduled.leave()
                    }
                }
                guard !TimerStore.isAlarmKitArmed(id: payload.id) else { continue }
                NotificationScheduler.cancel(id: payload.id)
                if !payload.isPaused && !payload.isExpired {
                    scheduled.enter()
                    NotificationScheduler.scheduleAlert(for: payload) { scheduled.leave() }
                }
            }
            if !changed.isEmpty { CloudSyncController.postStoreChangedAcrossProcesses() }
            // Nothing changed on a timer, but someone asked to join one of this person's
            // shares: say so, with the answer buttons (the app announces any others).
            // Only while this notification can still be changed: taking the request after
            // the time ran out (generic text already shown) marked it announced, and nothing
            // ever alerted about it.
            if changed.isEmpty, self.lock.withLock({ self.contentHandler != nil }),
               let request = CloudSyncController.takeAccessRequestAnnouncements(limit: 1).first {
                self.lock.withLock {
                    if let content = self.content {
                        NotificationScheduler.fillAccessRequest(content, label: request.label, name: request.name,
                                                                timerID: request.timerID, requesterID: request.requesterID)
                    }
                }
                return self.deliver()
            }
            scheduled.notify(queue: .global(qos: .userInitiated)) {
                self.describe(Array(changed.prefix(4)), more: changed.count - 1)
            }
        }
    }

    /// "Pasta" / "Sam paused" (+ "and 2 more"), from the record's last actor. Nothing to
    /// describe, or this phone's own change: keep the generic text, and quietly — an
    /// extension can't drop a notification without an Apple-granted entitlement.
    /// The first change in `list` someone else made: one of this account's own changes
    /// (Sync with iCloud on another of the person's devices) coming first made the whole
    /// alert generic and quiet, and Sam's pause in the same push lost its banner (deeper
    /// audit P9). At most four are looked up, one at a time.
    private func describe(_ list: [TimerPayload], more: Int) {
        guard let payload = list.first else { return quiet() }
        CloudSyncController.fetchLastChange(for: payload) { [weak self] attribution, byThisAccount in
            guard let self else { return }
            // One fewer "more": this account's own change isn't news here.
            if byThisAccount { return self.describe(Array(list.dropFirst()), more: max(0, more - 1)) }
            self.lock.withLock {
                guard let content = self.content else { return }
                content.title = payload.label
                if let attribution {
                    let phrase = CloudSyncController.attributionPhrase(name: attribution.name, action: attribution.action)
                    content.body = more > 0 ? String(localized: "\(phrase) · \(more) more changed") : phrase
                }
            }
            self.deliver()
        }
    }

    private func quiet() {
        lock.withLock {
            content?.sound = nil
            content?.interruptionLevel = .passive
        }
        deliver()
    }

    /// Calls the content handler exactly once, whichever path gets here first.
    private func deliver() {
        let handoff: (((UNNotificationContent) -> Void), UNNotificationContent)? = lock.withLock {
            guard let contentHandler, let content else { return nil }
            self.contentHandler = nil
            return (contentHandler, content.copy() as! UNNotificationContent)
        }
        if let (handler, content) = handoff { handler(content) }
    }

    /// Out of time (~30s): show what we have — the generic text if nothing resolved.
    override func serviceExtensionTimeWillExpire() {
        deliver()
    }
}
