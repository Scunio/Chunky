import CloudKit
import Testing

/// Recognition of our CloudKit progress push. Payloads mirror CloudKit's wire format for a
/// record-zone notification (`ck.fet` with `sid`/`dbs`); simulators can't deliver silent
/// pushes (`simctl push` rejects them), so this is the check that runs in CI.
struct RemoteProgressPushTests {
    private func payload(subscriptionID: String) -> [AnyHashable: Any] {
        [
            "aps": ["content-available": 1],
            "ck": [
                "ce": 2,
                "cid": "iCloud.com.scunio.Chunky",
                "nid": "1A2B3C4D-0000-0000-0000-000000000001",
                "fet": ["dbs": 1, "sid": subscriptionID, "zid": "RemoteProgress", "zoo": "__defaultOwner__"]
            ]
        ]
    }

    @Test func recognisesOurSubscription() {
        #expect(RemoteProgressSync.isProgressPush(payload(subscriptionID: RemoteProgressSync.pushSubscriptionID)))
    }

    @Test func ignoresCoreDataMirroringPush() {
        #expect(!RemoteProgressSync.isProgressPush(payload(subscriptionID: "com.apple.coredata.cloudkit.private.subscription")))
    }

    @Test func ignoresNonCloudKitPayload() {
        #expect(!RemoteProgressSync.isProgressPush(["aps": ["content-available": 1]]))
    }
}

/// When a push that couldn't be saved is tried again.
struct RemoteProgressRetryPolicyTests {
    @Test func fullOrSignedOutICloudWaitsForTheUser() {
        #expect(RemoteProgressRetryPolicy.needsUser(.quotaExceeded))
        #expect(RemoteProgressRetryPolicy.needsUser(.notAuthenticated))
        #expect(!RemoteProgressRetryPolicy.needsUser(.networkFailure))
        #expect(!RemoteProgressRetryPolicy.needsUser(.networkUnavailable))
    }

    @Test func suspensionLastsUntilResumeAndIsReportedOnce() {
        var policy = RemoteProgressRetryPolicy()
        let first = policy.suspend()
        let second = policy.suspend()
        #expect(first)
        #expect(!second)
        #expect(policy.isSuspended)
        policy.resume()
        #expect(!policy.isSuspended)
    }

    @Test func networkRetriesWaitLongerUpToTheLimit() {
        var policy = RemoteProgressRetryPolicy()
        let delays = (0..<8).map { _ in policy.nextRetryDelay() }
        #expect(delays == [45, 90, 180, 360, 720, 900, 900, 900])
        policy.succeeded()
        let afterSuccess = policy.nextRetryDelay()
        #expect(afterSuccess == 45)
    }
}
