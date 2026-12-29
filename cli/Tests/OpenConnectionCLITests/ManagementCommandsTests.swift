import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `profile`, `rulegroup` and `update-rule-groups`.
struct ManagementCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("profile list activate deactivate")
    func profileListActivateDeactivate() async {
        let s = service()
        let v36 = await invoke(["profile"], service: s)
        let list = v36
        #expect(list.status == 0)
        #expect(list.out.contains("home") && list.out.contains("Cafe") && list.out.contains("silentDeny"), "\(list.out)")
        let v37 = await invoke(["profile", "-a", "cafe"], service: s)
        let a = v37
        #expect(a.out == "Activated profile Cafe (cafe)\n")
        #expect(s.activeProfileID == "cafe")
        let v38 = await invoke(["profile"], service: s)
        let marked = v38
        #expect(marked.out.contains("*  cafe"), "\(marked.out)")
        let v39 = await invoke(["profile", "--activate", "HOME"], service: s)
        let byName = v39
        #expect(s.activeProfileID == "home")
        #expect(byName.status == 0)
        let v40 = await invoke(["profile", "-d"], service: s)
        let d = v40
        #expect(d.out == "Deactivated all profiles\n")
        #expect(s.activeProfileID == nil)
        let v41 = await invoke(["profile", "-a", "work"], service: s)
        let unknown = v41
        #expect(unknown.status == 1)
        let v42 = await invoke(["profile", "-a", "home", "-d"], service: s)
        let both = v42
        #expect(both.status == 2)
        let v43 = await invoke(["profile", "-j"], service: s)
        let json = v43
        #expect(json.out.contains("\"active\" : false"))
    }

    @Test("rule group list enable disable")
    func ruleGroupListEnableDisable() async {
        let s = service()
        let list = await invoke(["rulegroup"], service: s)
        #expect(
            list.out.contains("enabled") && list.out.contains("blocklist") && list.out.contains("Ad Blocklist") && list.out.contains("disabled"), "\(list.out)")
        let v44 = await invoke(["rulegroup", "-e", "Apple Apps", "-d", "blk"], service: s)
        let e = v44
        #expect(e.status == 0, "\(e.err)")
        #expect(e.out.contains("Enabled Apple Apps") && e.out.contains("Disabled Ad Blocklist"), "\(e.out)")
        let groups = s.configuration.policy.groups ?? []
        #expect(groups.first { $0.id == "apple" }?.enabled == true)
        #expect(groups.first { $0.id == "blk" }?.enabled == false)
        #expect(s.calls == ["updateConfiguration(7)"], "one request for both changes")
        let v45 = await invoke(["rulegroup", "-e", "apple"], service: s)
        let again = v45
        #expect(again.out.contains("already enabled"))
        #expect(s.calls.count == 1)
        let before = s.revision
        let v46 = await invoke(["rulegroup", "-e", "apple", "-d", "ghost"], service: s)
        let unknown = v46
        #expect(unknown.status == 1)
        #expect(s.revision == before)
        let v47 = await invoke(["rulegroup", "-e", "apple", "-d", "apple"], service: s)
        let clash = v47
        #expect(clash.status == 2)
    }

    @Test("a list goes by the name the app gave it")
    func aListGoesByTheNameTheAppGaveIt() async {
        let s = service()
        // As the app writes it: the group carries no name, the settings do.
        s.configuration.policy.groups = [RuleGroup(id: "9A6D", isBlocklist: true), RuleGroup(id: "file", name: "Old Name"), RuleGroup(id: "bare")]
        s.settingsData = Data(#"{"groups":{"9A6D":{"name":"Telemetry · Analytics SDKs"},"file":{"name":"Renamed"}}}"#.utf8)
        let list = await invoke(["rulegroup"], service: s)
        #expect(list.out.contains("Telemetry · Analytics SDKs") && list.out.contains("Renamed") && !list.out.contains("Old Name"), "\(list.out)")
        let json = await invoke(["rulegroup", "-j"], service: s)
        #expect(json.out.contains("Telemetry · Analytics SDKs"), "\(json.out)")
        let off = await invoke(["rulegroup", "-d", "telemetry · analytics sdks", "-d", "bare"], service: s)
        #expect(off.status == 0, "\(off.err)")
        #expect(off.out.contains("Disabled Telemetry · Analytics SDKs") && off.out.contains("Disabled bare"), "\(off.out)")
        #expect(s.configuration.policy.groups?.first { $0.id == "9A6D" }?.enabled == false)
        s.subs = [
            SubscriptionInfo(descriptor: SubscriptionDescriptor(id: "sub", url: "https://example.com/l", kind: .blocklist, groupID: "9A6D"), phase: .upToDate)
        ]
        s.updateOutcomes["sub"] = .failed
        let update = await invoke(["update-rule-groups", "-b"], service: s)
        #expect(update.out.contains("Telemetry · Analytics SDKs: failed"), "\(update.out)")
        let schedule = await invoke(["update-rule-groups", "--schedule", "monthly", "Telemetry · Analytics SDKs"], service: s)
        #expect(schedule.status == 0 && schedule.out.contains("Telemetry · Analytics SDKs: monthly"), "\(schedule.out)\(schedule.err)")
    }

    @Test("rule group can be switched off in one profile only")
    func ruleGroupCanBeSwitchedOffInOneProfileOnly() async {
        let s = service()
        let off = await invoke(["rulegroup", "--profile", "Cafe", "-d", "blk"], service: s)
        #expect(off.status == 0, "\(off.err)")
        #expect(off.out.contains("is off in Cafe"), "\(off.out)")
        let group = s.configuration.policy.groups?.first { $0.id == "blk" }
        #expect(group?.enabled == true, "the global switch is untouched")
        #expect(group?.disabledInProfiles == ["cafe"])
        let list = await invoke(["rulegroup"], service: s)
        #expect(list.out.contains("OFF IN") && list.out.contains("Cafe"), "\(list.out)")
        let again = await invoke(["rulegroup", "--profile", "cafe", "-d", "blk"], service: s)
        #expect(again.out.contains("already is off"), "\(again.out)")
        let on = await invoke(["rulegroup", "--profile", "Cafe", "-e", "blk"], service: s)
        #expect(on.out.contains("applies again in Cafe"), "\(on.out)")
        #expect(s.configuration.policy.groups?.first { $0.id == "blk" }?.disabledInProfiles == nil)
        let unknown = await invoke(["rulegroup", "--profile", "Office", "-d", "blk"], service: s)
        #expect(unknown.status != 0)
    }

    @Test("update rule groups selects and reports failures")
    func updateRuleGroupsSelectsAndReportsFailures() async {
        let s = service()
        func info(_ id: String, group: String, kind: SubscriptionKindWire = .ruleGroup, active: Bool = true) -> SubscriptionInfo {
            SubscriptionInfo(
                descriptor: SubscriptionDescriptor(id: id, url: "https://example.com/\(id)", kind: kind, groupID: group, active: active), phase: .upToDate)
        }
        s.subs = [
            info("apple-apps", group: "apple"), info("thirdparty", group: "tp"), info("ads", group: "blk", kind: .blocklist),
            info("off", group: "x", active: false)
        ]
        let v48 = await invoke(["update-rule-groups"], service: s)
        let all = v48
        #expect(all.status == 0, "\(all.err)")
        #expect(s.calls == ["updateSubscription(apple-apps,false)", "updateSubscription(thirdparty,false)"])
        #expect(all.out.contains("Apple Apps: updated"))
        let v49 = await invoke(["update-rule-groups", "-a"], service: s)
        let a = v49
        #expect(a.out.components(separatedBy: "\n").filter { $0.contains(":") }.count == 1)
        let t = await invoke(["update-rule-groups", "-t", "-b", "--force"], service: s)
        #expect(t.out.contains("thirdparty") && t.out.contains("Ad Blocklist") && !t.out.contains("Apple Apps"), "\(t.out)")
        #expect(s.calls.contains("updateSubscription(ads,true)"))
        s.updateOutcomes["thirdparty"] = .failed
        let v50 = await invoke(["update-rule-groups", "-t"], service: s)
        let f = v50
        #expect(f.status == 1)
        #expect(f.out.contains("failed - HTTP 500"))
        #expect(f.err.contains("1 of 1"))
        s.subs = []
        let v51 = await invoke(["update-rule-groups"], service: s).out
        #expect(v51.contains("No matching"))
    }

    @Test("update rule groups sets the schedule of named lists")
    func updateRuleGroupsSetsTheScheduleOfNamedLists() async {
        let s = service()
        s.subs = [
            SubscriptionInfo(descriptor: SubscriptionDescriptor(id: "ads", url: "https://example.com/ads", kind: .blocklist, groupID: "blk"), phase: .upToDate),
            SubscriptionInfo(descriptor: SubscriptionDescriptor(id: "tp", url: "https://example.com/tp", kind: .ruleGroup, groupID: "tp"), phase: .upToDate)
        ]
        let monthly = await invoke(["update-rule-groups", "--schedule", "monthly", "ads"], service: s)
        #expect(monthly.status == 0, "\(monthly.err)")
        #expect(monthly.out.contains("Ad Blocklist: monthly"), "\(monthly.out)")
        #expect(s.calls == ["setSubscriptionSchedule(ads,2592000)"])
        #expect(s.subs[0].descriptor.updateIntervalSeconds == 2_592_000)
        let bad = await invoke(["update-rule-groups", "--schedule", "daily", "ads"], service: s)
        #expect(bad.status != 0)
        let unknown = await invoke(["update-rule-groups", "--schedule", "manual", "nothing"], service: s)
        #expect(unknown.status != 0)
    }
}
