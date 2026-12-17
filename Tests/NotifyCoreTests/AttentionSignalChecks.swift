import NotifyCore

func attentionSignalChecks() {
    let digest = MobileAttentionSignal(category: "digest", persona: "digital-vinav")
    let approval = MobileAttentionSignal(category: "approval", persona: nil)
    let urgent = MobileAttentionSignal(category: "urgent", persona: "digital-vinav")
    check(MobileAttentionSignal.top(of: [digest, approval, urgent]) == approval, "approval outranks urgent and digest")
    check(MobileAttentionSignal.top(of: [digest, urgent]) == urgent, "urgent outranks digest")
    check(MobileAttentionSignal.top(of: []) == nil, "no waiting work, no signal")
    check(MobileAttentionSignal(category: "info", persona: "digital-vinav").alerts == false, "info never alerts")
    check(approval.alerts, "approval alerts")
    var message: [String: Any] = ["type": "attention", "waiting": true, "changed": true]
    urgent.write(into: &message)
    check(message["category"] as? String == "urgent" && message["persona"] as? String == "digital-vinav", "signal words ride on the command")
}
