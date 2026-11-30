#if os(iOS) && !targetEnvironment(macCatalyst)
@preconcurrency import ActivityKit
import Foundation

@available(iOS 16.1, *)
extension Pushctl {
    public func observeLiveActivity<Attributes: ActivityAttributes>(
        _ activity: Activity<Attributes>,
        targetId: String? = nil,
        onRegistration: ((PushctlPushTarget) -> Void)? = nil,
        onError: ((Error) -> Void)? = nil
    ) -> Task<Void, Never> {
        let id = targetId ?? activity.id
        return Task { [weak self] in
            guard let self else { return }
            let upload = Task {
                var uploadedToken: Data?
                if let current = activity.pushToken, !activity.activityState.isTerminal,
                   await uploadLiveActivityToken(.liveActivityUpdate, id: id, token: current, onRegistration: onRegistration, onError: onError) {
                    uploadedToken = current
                }
                for await token in activity.pushTokenUpdates {
                    guard !Task.isCancelled, !activity.activityState.isTerminal else { return }
                    if token != uploadedToken,
                       await uploadLiveActivityToken(.liveActivityUpdate, id: id, token: token, onRegistration: onRegistration, onError: onError) {
                        uploadedToken = token
                    }
                }
            }
            defer { upload.cancel() }

            if !activity.activityState.isTerminal {
                for await state in activity.activityStateUpdates {
                    guard !Task.isCancelled else { return }
                    if state.isTerminal { break }
                }
            }
            guard !Task.isCancelled, activity.activityState.isTerminal else { return }
            upload.cancel()
            await upload.value
            do {
                try await waitForRegistration()
                try Task.checkCancellation()
                try await removePushTarget(targetId: id)
            } catch is CancellationError {
                return
            } catch {
                onError?(error)
            }
        }
    }

    public func observeLiveActivities<Attributes: ActivityAttributes>(
        of attributes: Attributes.Type,
        pushToStartTargetId: String? = nil,
        onRegistration: ((PushctlPushTarget) -> Void)? = nil,
        onError: ((Error) -> Void)? = nil
    ) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            var activities: [String: Task<Void, Never>] = [:]
            let pushToStart: Task<Void, Never>?
            if #available(iOS 17.2, *), let pushToStartTargetId {
                pushToStart = observePushToStartTokens(
                    of: attributes, targetId: pushToStartTargetId, onRegistration: onRegistration, onError: onError
                )
            } else {
                pushToStart = nil
            }
            defer {
                pushToStart?.cancel()
                activities.values.forEach { $0.cancel() }
            }

            for activity in Activity<Attributes>.activities where !activity.activityState.isTerminal {
                activities[activity.id] = observeLiveActivity(activity, onRegistration: onRegistration, onError: onError)
            }
            for await activity in Activity<Attributes>.activityUpdates {
                guard !Task.isCancelled else { return }
                if activities[activity.id] == nil, !activity.activityState.isTerminal {
                    activities[activity.id] = observeLiveActivity(activity, onRegistration: onRegistration, onError: onError)
                }
            }
        }
    }

    @available(iOS 17.2, *)
    private func observePushToStartTokens<Attributes: ActivityAttributes>(
        of _: Attributes.Type,
        targetId: String,
        onRegistration: ((PushctlPushTarget) -> Void)?,
        onError: ((Error) -> Void)?
    ) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            var uploadedToken: Data?
            if let current = Activity<Attributes>.pushToStartToken,
               await uploadLiveActivityToken(.liveActivityStart, id: targetId, token: current, onRegistration: onRegistration, onError: onError) {
                uploadedToken = current
            }
            for await token in Activity<Attributes>.pushToStartTokenUpdates {
                guard !Task.isCancelled else { return }
                if token != uploadedToken,
                   await uploadLiveActivityToken(.liveActivityStart, id: targetId, token: token, onRegistration: onRegistration, onError: onError) {
                    uploadedToken = token
                }
            }
        }
    }

    private func uploadLiveActivityToken(
        _ type: PushctlPushTargetType,
        id: String,
        token: Data,
        onRegistration: ((PushctlPushTarget) -> Void)?,
        onError: ((Error) -> Void)?
    ) async -> Bool {
        do {
            try await waitForRegistration()
            try Task.checkCancellation()
            let target = try await registerPushTarget(type, targetId: id, identifier: token)
            onRegistration?(target)
            return true
        } catch is CancellationError {
            return false
        } catch {
            onError?(error)
            return false
        }
    }
}

@available(iOS 16.1, *)
private extension ActivityState {
    var isTerminal: Bool { self == .ended || self == .dismissed }
}
#endif
