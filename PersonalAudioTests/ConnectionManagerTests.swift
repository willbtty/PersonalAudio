import Foundation
import Testing
@testable import PersonalAudio

@Suite struct AddressSelectionTests {
    let addresses = [Fixtures.primary, Fixtures.backup]

    @Test func prefersPrimaryWhenBothAnswer() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        probe.set("100.64.0.5", reachable: true)
        let selection = await ConnectionManager.selectAddress(from: addresses, probe: probe, gracePeriod: .milliseconds(200))
        #expect(selection?.index == 0)
    }

    @Test func fallsBackToBackupWhenPrimaryIsDown() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: false)
        probe.set("100.64.0.5", reachable: true)
        let selection = await ConnectionManager.selectAddress(from: addresses, probe: probe, gracePeriod: .milliseconds(200))
        #expect(selection?.index == 1)
    }

    @Test func returnsNilWhenEverythingIsDown() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: false)
        probe.set("100.64.0.5", reachable: false)
        let selection = await ConnectionManager.selectAddress(from: addresses, probe: probe, gracePeriod: .milliseconds(200))
        #expect(selection == nil)
    }

    @Test func waitsBrieflyForASlowerPrimary() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true, delay: .milliseconds(150))
        probe.set("100.64.0.5", reachable: true)
        let selection = await ConnectionManager.selectAddress(from: addresses, probe: probe, gracePeriod: .milliseconds(800))
        #expect(selection?.index == 0)
    }

    @Test func doesNotWaitForAHangingPrimaryBeyondGrace() async {
        let probe = FakeProbe()
        // A primary that hangs (e.g. a home LAN IP while away) must not hold up the backup:
        // selection returns after the grace period and cancels the hanging probe. The bound is
        // generous because CI machines are noisy; without cancellation this would take 30 s.
        probe.set("abs.example.com", reachable: true, delay: .seconds(30))
        probe.set("100.64.0.5", reachable: true)
        let clock = ContinuousClock()
        let start = clock.now
        let selection = await ConnectionManager.selectAddress(from: addresses, probe: probe, gracePeriod: .milliseconds(200))
        let elapsed = clock.now - start
        #expect(selection?.index == 1)
        #expect(elapsed < .seconds(15))
    }
}

@Suite struct ConnectionManagerTests {
    @Test func resolvesToBackupThenFailsBackToPrimary() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: false)
        probe.set("100.64.0.5", reachable: true)
        let manager = ConnectionManager(configuration: Fixtures.configuration, probe: probe, store: nil, primaryGracePeriod: .milliseconds(100))

        let first = await manager.resolve()
        #expect(first == Fixtures.backup)
        #expect(manager.isUsingBackup)

        probe.set("abs.example.com", reachable: true)
        await manager.checkPrimaryForFailBack()
        #expect(manager.activeAddress == Fixtures.primary)
        #expect(manager.isUsingBackup == false)
    }

    @Test func reportFailureMovesToBackup() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        probe.set("100.64.0.5", reachable: true)
        let manager = ConnectionManager(configuration: Fixtures.configuration, probe: probe, store: nil, primaryGracePeriod: .milliseconds(100))
        #expect(await manager.resolve() == Fixtures.primary)

        probe.set("abs.example.com", reachable: false)
        let next = await manager.reportFailure(baseURL: Fixtures.primary.url)
        #expect(next == Fixtures.backup)
        #expect(manager.activeBaseURL == Fixtures.backup.url)
    }

    @Test func goesOfflineWhenNothingAnswers() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: false)
        probe.set("100.64.0.5", reachable: false)
        let manager = ConnectionManager(configuration: Fixtures.configuration, probe: probe, store: nil, primaryGracePeriod: .milliseconds(100))
        #expect(await manager.resolve() == nil)
        #expect(manager.state == .offline)
    }

    @Test func notifiesWhenActiveAddressChanges() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        probe.set("100.64.0.5", reachable: true)
        let manager = ConnectionManager(configuration: Fixtures.configuration, probe: probe, store: nil, primaryGracePeriod: .milliseconds(100))
        var changes: [ServerAddress?] = []
        manager.onActiveAddressChange = { changes.append($0) }
        await manager.resolve()
        probe.set("abs.example.com", reachable: false)
        await manager.reportFailure(baseURL: Fixtures.primary.url)
        #expect(changes == [Fixtures.primary, Fixtures.backup])
    }

    @Test func checkAllReportsEveryAddress() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: false)
        probe.set("100.64.0.5", reachable: true, version: "2.30.0")
        let manager = ConnectionManager(configuration: Fixtures.configuration, probe: probe, store: nil)
        let chosen = await manager.checkAllAddresses()
        #expect(chosen == Fixtures.backup)
        #expect(manager.addressStatuses[Fixtures.primary.id] == .unreachable(reason: "down"))
        #expect(manager.addressStatuses[Fixtures.backup.id] == .reachable(serverVersion: "2.30.0"))
        #expect(manager.serverVersion == "2.30.0")
    }
}
