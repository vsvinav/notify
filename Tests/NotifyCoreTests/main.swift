import Foundation
@testable import NotifyCore

do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("notify-setup-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        do { try FileManager.default.removeItem(at: root) }
        catch { preconditionFailure("Could not clean up setup fixture: \(error)") }
    }
    let executableDirectory = root.appendingPathComponent("directory/copilot")
    try FileManager.default.createDirectory(at: executableDirectory, withIntermediateDirectories: true)
    let bin = root.appendingPathComponent("tools with ' quotes")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let fakeCLI = bin.appendingPathComponent("copilot")
    try Data("#!/bin/sh\nexit 99\n".utf8).write(to: fakeCLI)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
    precondition(AgentSetup.findExecutable("copilot", path: "relative:\(executableDirectory.deletingLastPathComponent().path):\(bin.path)") == fakeCLI,
                 "Setup must ignore relative PATH entries and executable directories")
    precondition(!AgentSetup.supportsNodeVersion("v22.17.0") &&
                 AgentSetup.supportsNodeVersion("v22.18.0") &&
                 AgentSetup.supportsNodeVersion("v25.2.1") &&
                 !AgentSetup.supportsNodeVersion("v22.18.0-rc.1"),
                 "Setup must distinguish compatible Node releases from old or prerelease runtimes")
    let launcher = bin.appendingPathComponent("notify")
    try Data("#!/bin/sh\nprintf '%s' \"$1\"\n".utf8).write(to: launcher)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
    let command = AgentSetup.launchCommand(launcher: launcher, agent: .claude, searchPath: bin.path)
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", command]
    task.standardOutput = pipe
    try task.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    precondition(task.terminationStatus == 0 && String(decoding: output, as: UTF8.self) == "claude",
                 "Copied commands must safely preserve spaces and quotes in installed paths")
    let scripts = root.appendingPathComponent("bridge/dist")
    let targetHome = root.appendingPathComponent("isolated-copilot-home")
    try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
    let encodedHome = String(decoding: try JSONEncoder().encode(targetHome.path), as: UTF8.self)
    let setupModule = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bridge/src/setup.ts")
    let encodedModule = String(decoding: try JSONEncoder().encode(setupModule.absoluteString), as: UTF8.self)
    let installer = """
    if (process.env.COPILOT_HOME !== \(encodedHome)) throw new Error("Installer must use the displayed destination, not inherited COPILOT_HOME");
    const {setupCopilot} = await import(\(encodedModule));
    await setupCopilot();
    """
    try Data(installer.utf8).write(to: scripts.appendingPathComponent("cli.js"))
    let snapshot = try AgentSetup.inspect(resources: root, copilotHome: targetHome)
    try AgentSetup.installCopilot(snapshot)
    precondition(FileManager.default.fileExists(atPath: snapshot.extensionPath.path), "Native setup must install into its displayed isolated destination")
    try AgentSetup.installCopilot(snapshot)
    try Data("// Another extension owns this file".utf8).write(to: snapshot.extensionPath)
    do {
        try AgentSetup.installCopilot(snapshot)
        preconditionFailure("Native setup must preserve an existing extension")
    } catch {
        precondition(AgentSetup.failureDescription(error).contains("Not replacing an existing extension"),
                     "Installer refusal must remain explicit")
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

attentionSignalChecks()

var framer = LineFramer(limit: 32)
let partial = try framer.append(Data("{\"x\":".utf8))
check(partial.isEmpty, "Partial frames must not decode")
let frames = try framer.append(Data("1}\n{}\n".utf8))
check(frames.count == 2, "Coalesced frames must split")
do {
    _ = try framer.append(Data(repeating: 65, count: 33))
    preconditionFailure("Oversized frames must be rejected")
} catch ProtocolError.oversized {}

let json = """
{"id":"r1","kind":"question","title":"Pick","detail":"","autoEligible":false,
"questions":[{"id":"0","text":"Pick","multiple":false,"allowFreeform":false,
"options":[{"label":"A","description":""},{"label":"B","description":""}]}]}
"""
let request = try JSONDecoder().decode(AgentRequest.self, from: Data(json.utf8))
check(!request.accepts(decision: "answer", answers: [:]), "Missing answers must be rejected")
check(!request.accepts(decision: "answer", answers: ["0": ["A", "B"]]), "Single-select cannot accept two answers")
check(!request.accepts(decision: "answer", answers: ["0": ["C"]]), "Unknown options must be rejected")
check(request.accepts(decision: "answer", answers: ["0": ["A"]]), "Valid selection must be accepted")
check(request.accepts(decision: "deny", answers: [:]), "User can decline")
check(!request.accepts(decision: "allow", answers: [:]), "Permission approval cannot answer a question")
print("Native protocol checks passed")

let scopedJSON = """
{"id":"scope","kind":"permission","title":"Allow command?","detail":"","autoEligible":false,"questions":[],
"permissionOptions":[{"id":"session","label":"Allow every time in this session","detail":"Only npm test"}]}
"""
let scopedRequest = try JSONDecoder().decode(AgentRequest.self, from: Data(scopedJSON.utf8))
var keyboard = ReplyWorkspace()
check(keyboard.choice(for: scopedRequest) == .allowOnce, "New permissions must default to Allow once")
keyboard.moveChoice(-1, for: scopedRequest)
check(keyboard.choice(for: scopedRequest) == .deny, "Up must wrap to the final visible choice")
keyboard.moveChoice(1, for: scopedRequest)
keyboard.moveChoice(1, for: scopedRequest)
check(keyboard.choice(for: scopedRequest) == .scope("session"), "Down must highlight the exact offered scope")
check(keyboard.choice(for: request) == .option(question: "0", label: "A"), "Highlights must not leak to another request")
keyboard.moveChoice(1, for: request)
keyboard.toggleOption("B", question: request.questions[0], request: request)
check(keyboard.drafts[request.id]?.answers(for: request) == ["0": ["B"]], "Keyboard selection must use the same answer draft as clicking")
check(keyboard.choice(for: request) == .send, "A completed single-choice answer must move to Send")
let multipleRequest = try JSONDecoder().decode(AgentRequest.self, from: Data(json.replacingOccurrences(of: "\"multiple\":false", with: "\"multiple\":true").utf8))
keyboard.toggleOption("A", question: multipleRequest.questions[0], request: multipleRequest)
check(keyboard.drafts[request.id]?.selections["0"] == ["B", "A"], "Multi-select must retain earlier choices")
check(keyboard.choice(for: multipleRequest) == .option(question: "0", label: "A"), "Multi-select must stay on the toggled choice, not submit early")
keyboard.resolve(scopedRequest.id)
check(keyboard.choice(for: scopedRequest) == .allowOnce, "Resolved scope highlights must be discarded")
let invalidScope = scopedJSON.replacingOccurrences(of: "\"id\":\"session\"", with: "\"id\":\"\"")
let invalidScopedRequest = try JSONDecoder().decode(AgentRequest.self, from: Data(invalidScope.utf8))
check(!invalidScopedRequest.isValid, "Invalid permission choice identities must be rejected")
check(scopedRequest.accepts(decision: "allow", answers: [:], permissionOptionID: "session"), "Offered permission scopes must be accepted")
check(!scopedRequest.accepts(decision: "allow", answers: [:], permissionOptionID: "forged"), "Unknown permission scopes must be rejected")
check(!scopedRequest.accepts(decision: "deny", answers: [:], permissionOptionID: "session"), "Denials cannot carry permission grants")
let feedbackRequest = try JSONDecoder().decode(AgentRequest.self, from: Data(scopedJSON.replacingOccurrences(of: "\"questions\":[]", with: "\"questions\":[],\"supportsFeedback\":true").utf8))
check(feedbackRequest.accepts(decision: "deny", answers: [:], feedback: "Use the existing test command instead."), "Offered denial feedback must reach the agent")
check(!scopedRequest.accepts(decision: "deny", answers: [:], feedback: "Different command"), "Legacy adapters must not silently discard feedback")
check(!feedbackRequest.accepts(decision: "allow", answers: [:], feedback: "Different command"), "Feedback must never accompany approval")
check(!feedbackRequest.accepts(decision: "deny", answers: [:], feedback: " \n"), "Blank instructions must be rejected")
check(!feedbackRequest.accepts(decision: "deny", answers: [:], feedback: String(repeating: "x", count: 4001)), "Oversized instructions must be rejected")

var registry = SessionRegistry()
registry.register(id: "s1", agent: "claude", cwd: "/project")
try registry.add(request, to: "s1")
check(registry.sessions["s1"]?.state == "waiting", "Pending questions must show waiting")
check(!registry.canReply(sessionID: "other", requestID: "r1", decision: "deny", answers: [:]), "Cross-session replies must fail")
check(registry.canReply(sessionID: "s1", requestID: "r1", decision: "answer", answers: ["0": ["A"]]), "Matching reply must pass")
registry.disconnect("s1")
check(!registry.canReply(sessionID: "s1", requestID: "r1", decision: "answer", answers: ["0": ["A"]]), "Disconnected prompts cannot be answered")
registry.register(id: "s1", agent: "claude", cwd: "/project")
check(registry.sessions["s1"]?.requests.isEmpty == true, "Reconnect must wait for replay rather than revive stale prompts")
try registry.add(request, to: "s1")
registry.resolve(sessionID: "s1", requestID: "r1")
check(!registry.canReply(sessionID: "s1", requestID: "r1", decision: "deny", answers: [:]), "Resolved prompts cannot be replayed")
print("Native session correlation checks passed")

let emptyArrayJSON = """
{"id":"q0","kind":"question","title":"Checks","detail":"","autoEligible":false,
"questions":[{"id":"checks","text":"Checks","multiple":true,"minimumSelections":0,"required":true,
"allowFreeform":false,"options":[{"label":"Unit","description":""}]}]}
"""
let emptyArray = try JSONDecoder().decode(AgentRequest.self, from: Data(emptyArrayJSON.utf8))
check(emptyArray.accepts(decision: "answer", answers: ["checks": []]), "Required arrays can explicitly select none")
check(!emptyArray.accepts(decision: "answer", answers: [:]), "A required field cannot be omitted")

do {
    let json = #"{"id":"r1","kind":"question","title":"Digest","detail":"","autoEligible":false,"category":"digest","questions":[{"id":"0","text":"Items","multiple":true,"allowFreeform":false,"options":[{"label":"A","description":""}]}]}"#
    let request = try JSONDecoder().decode(AgentRequest.self, from: Data(json.utf8))
    check(request.category == "digest", "Category must decode")
    check(request.isValid, "Known category is valid")
    check(request.effectiveCategory == "digest", "effectiveCategory returns the category")
    check(request.blocksAttention == false, "digest does not block attention")

    let bogus = json.replacingOccurrences(of: "\"digest\"", with: "\"bogus\"")
    let invalid = try JSONDecoder().decode(AgentRequest.self, from: Data(bogus.utf8))
    check(!invalid.isValid, "Unknown category is rejected")

    let plain = json.replacingOccurrences(of: ",\"category\":\"digest\"", with: "")
    let legacy = try JSONDecoder().decode(AgentRequest.self, from: Data(plain.utf8))
    check(legacy.isValid && legacy.effectiveCategory == "approval" && legacy.blocksAttention, "Missing category means approval")

    check(Persona.displayName("digital-vinav") == "Digital Vinav" && Persona.displayName("ops-bot") == "Ops Bot"
          && Persona.displayName("solo") == "Solo" && Persona.displayName("a--b") == "A B", "Display name capitalises each word of the slug")

    var personaRegistry = SessionRegistry()
    personaRegistry.register(id: "dv", agent: "copilot", cwd: "")
    personaRegistry.title("dv", text: "Some other title")
    personaRegistry.persona("dv", value: "ops-bot", stopCommandAvailable: { $0 == "ops-bot" })
    check(personaRegistry.sessions["dv"]?.persona == "ops-bot", "Persona is stored on the session")
    check(personaRegistry.sessions["dv"]?.name == "Ops Bot", "Persona display name wins over the title")
    check(personaRegistry.sessions["dv"]?.stoppable == true, "Session is stoppable when the persona has a stop command")
    personaRegistry.persona("dv", value: "bad persona!", stopCommandAvailable: { _ in true })
    check(personaRegistry.sessions["dv"]?.persona == "ops-bot", "Malformed persona is ignored")
    personaRegistry.persona("dv", value: "Ops-Bot", stopCommandAvailable: { _ in true })
    check(personaRegistry.sessions["dv"]?.persona == "ops-bot", "Uppercase persona is ignored")
    personaRegistry.register(id: "dv", agent: "copilot", cwd: "")
    check(personaRegistry.sessions["dv"]?.persona == "ops-bot" && personaRegistry.sessions["dv"]?.stoppable == true, "Persona and stoppable survive a reconnect")
    personaRegistry.register(id: "plain", agent: "copilot", cwd: "")
    personaRegistry.persona("plain", value: "other-helper", stopCommandAvailable: { _ in false })
    check(personaRegistry.sessions["plain"]?.stoppable == false, "Session without a stop command is not stoppable")
    var personaWorkspace = MobileWorkspace()
    let personaRows = (try JSONSerialization.jsonObject(with: personaWorkspace.overview(
        sessions: [personaRegistry.sessions["dv"]!, personaRegistry.sessions["plain"]!], colors: [:])) as! [String: Any])["sessions"] as! [[String: Any]]
    check(personaRows[0]["stoppable"] as? Bool == true && personaRows[0]["name"] as? String == "Ops Bot"
          && personaRows[1]["stoppable"] as? Bool == false, "Overview tells the phone which sessions are stoppable")
}

var replies = ReplyWorkspace()
replies.update(requestIDs: ["first"])
replies.drafts["first"] = ReplyDraft(selections: ["0": ["A"]], freeText: ["1": "Draft"])
replies.drafts["first"]?.feedback = "Do not change the lockfile."
replies.update(requestIDs: ["new", "first"])
check(replies.floatingID == "first", "New arrivals cannot replace an in-progress floating reply")
replies.next(requestIDs: ["new", "first"])
check(replies.floatingID == "new", "Next request switches explicitly")
replies.update(requestIDs: ["first"])
check(replies.drafts["first"]?.freeText["1"] == "Draft", "Draft survives switching requests")
check(replies.drafts["first"]?.feedback == "Do not change the lockfile.", "Denial instructions survive switching requests")
var reconnectReplies = ReplyWorkspace()
reconnectReplies.update(requestIDs: ["first", "second"])
reconnectReplies.next(requestIDs: ["first", "second"])
reconnectReplies.update(requestIDs: [])
reconnectReplies.update(requestIDs: ["first"])
reconnectReplies.update(requestIDs: ["first", "second"])
check(reconnectReplies.floatingID == "second", "Temporary disconnect and incremental replay must preserve notification selection")
replies.resolve("first")
check(replies.drafts["first"] == nil, "Resolved drafts are removed")
print("Native reply draft checks passed")

let appearanceRoot = FileManager.default.temporaryDirectory.appendingPathComponent("notify-colors-" + UUID().uuidString)
var appearance = try SessionAppearance.load(from: appearanceRoot)
var colored = SessionRecord(id: "transport", agent: "copilot", cwd: "/project")
colored.sourceSessionID = "saved-chat"
let originalColor = appearance.color(for: colored)
try appearance.set(0xC89FEB, for: colored, in: appearanceRoot)
check(appearance.color(for: colored) == 0xC89FEB, "Custom color must apply to the selected session")
let reloadedAppearance = try SessionAppearance.load(from: appearanceRoot)
let resumedColor = SessionRecord(id: "saved-chat", agent: "copilot", cwd: "/project")
check(reloadedAppearance.color(for: resumedColor) == 0xC89FEB, "Color follows canonical identity across transport/resume")
check(reloadedAppearance.overrides["other"] == nil, "Color changes cannot affect other sessions")
try appearance.set(nil, for: resumedColor, in: appearanceRoot)
check(appearance.color(for: colored) == originalColor, "Reset must restore the deterministic accent")
let suggestions = appearance.suggestedColors(for: colored, among: [])
var occupied: [SessionRecord] = []
for (index, color) in suggestions.enumerated() {
    var peer = SessionRecord(id: "color-peer-\(index)", agent: "copilot", cwd: "/project")
    peer.sourceSessionID = "color-chat-\(index)"
    try appearance.set(color, for: peer, in: appearanceRoot)
    occupied.append(peer)
}
var duplicate = SessionRecord(id: "same-chat-another-transport", agent: "copilot", cwd: "/project")
duplicate.sourceSessionID = occupied[0].sourceSessionID
occupied.append(duplicate)
var offline = SessionRecord(id: "offline-color", agent: "copilot", cwd: "/project")
offline.connected = false
try appearance.set(suggestions[0], for: offline, in: appearanceRoot)
occupied.append(offline)
check(appearance.suggestedColors(for: colored, among: occupied).first == suggestions[0],
      "Color usage must count connected canonical sessions once, ignoring disconnected copies")
let extraColorPeer = SessionRecord(id: "extra-color-peer", agent: "copilot", cwd: "/project")
try appearance.set(suggestions[0], for: extraColorPeer, in: appearanceRoot)
occupied.append(extraColorPeer)
check(appearance.suggestedColors(for: colored, among: occupied).first == suggestions[1],
      "The next suggestion must prefer a less-used color over its normal cycling order")
var visited = Set<UInt32>()
for _ in suggestions.indices {
    let current = appearance.color(for: colored)
    let next = appearance.suggestedColors(for: colored, among: []).first { $0 != current }!
    check(visited.insert(next).inserted, "Least-used cycling must traverse all unused choices, not bounce between two colors")
    try appearance.set(next, for: colored, in: appearanceRoot)
}
try FileManager.default.removeItem(at: appearanceRoot)

func activity(_ id: String, detail: String = "Observed output") throws -> ActivityEntry {
    try JSONDecoder().decode(ActivityEntry.self, from: JSONSerialization.data(withJSONObject: [
        "id": id, "kind": "tool", "title": "Run tests", "detail": detail, "status": "running",
        "timestamp": "2026-11-13T20:00:00Z"
    ]))
}
var timeline = SessionActivity()
try timeline.receive(activity("one"))
try timeline.receive(activity("two"))
try timeline.receive(activity("one", detail: "New output"))
check(timeline.entries.map(\.id) == ["one", "two"], "Streaming updates preserve order and deduplicate replay")
check(timeline.entries.first?.detail == "New output", "Existing timeline events update in place")
for n in 0..<330 { try timeline.receive(activity("event-\(n)", detail: String(repeating: "x", count: 16000))) }
check(timeline.entries.count <= 300 && timeline.byteCount <= 524288 && timeline.truncated,
      "Activity must bound memory and indicate truncation")
do {
    try timeline.receive(activity("", detail: "Invalid"))
    preconditionFailure("Invalid event identity must be rejected")
} catch ProtocolError.invalid {}
print("Native session appearance and bounded activity checks passed")
do {
    func team(_ agents: [[String: Any]], running: Int = 1, idle: Int = 0, truncated: Bool = false) throws -> SubagentTeam {
        try JSONDecoder().decode(SubagentTeam.self, from: JSONSerialization.data(withJSONObject: [
            "agents": agents, "runningCount": running, "idleCount": idle, "truncated": truncated
        ]))
    }
    let worker: [String: Any] = ["id": "child", "name": "Reviewer", "task": "Review the changes", "status": "running"]
    var teams = SessionRegistry()
    teams.register(id: "parent", agent: "copilot", cwd: "/project")
    let snapshot = try team([worker])
    try teams.team("parent", snapshot: snapshot)
    check(teams.sessions["parent"]?.team?.runningCount == 1, "A real task snapshot supplies the active count")
    let mismatched = try team([worker], running: 0)
    let duplicate = try team([worker, worker], running: 2)
    let oversized = try team(Array(repeating: worker, count: 101), running: 101)
    for invalid in [mismatched, duplicate, oversized] {
        do {
            try teams.team("parent", snapshot: invalid)
            preconditionFailure("Invalid task snapshots must be rejected")
        } catch ProtocolError.invalid {}
        check(teams.sessions["parent"]?.team?.error != nil && teams.sessions["parent"]?.team?.agents.isEmpty == true,
              "Invalid team snapshots must retire stale child targets until a fresh valid team arrives")
    }
    let partial = try team([worker], running: 150, truncated: true)
    check(partial.isValid, "Capped detail must retain the runtime's complete running count")
    var malformedParent = worker
    malformedParent["parentKnown"] = true
    malformedParent["parentAgentID"] = "child"
    let selfParent = try team([malformedParent])
    check(!selfParent.isValid, "An agent cannot be its own parent")
    malformedParent["parentAgentID"] = String(repeating: "p", count: 129)
    let longParent = try team([malformedParent])
    check(!longParent.isValid, "Parent identities must use the same wire bounds as agent identities")
    let linked = try team([
        ["id": "lead", "name": "Lead", "task": "", "status": "running", "parentKnown": true],
        ["id": "nested", "name": "Nested", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "lead"],
        ["id": "unknown", "name": "Unknown", "task": "", "status": "running"],
        ["id": "orphan", "name": "Orphan", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "missing"],
        ["id": "cycle-a", "name": "A", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "cycle-b"],
        ["id": "cycle-b", "name": "B", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "cycle-a"]
    ], running: 6)
    let hierarchy = SubagentHierarchy(agents: linked.agents)
    check(hierarchy.roots.map(\.id) == ["lead"], "Only observed main-agent spawns belong under the main node")
    check(hierarchy.children["lead"]?.map(\.id) == ["nested"], "Nested children keep the exact spawning parent")
    check(Set(hierarchy.unlinked.map(\.id)) == Set(["unknown", "orphan", "cycle-a", "cycle-b"]),
          "Unknown, missing and cyclic parents remain visible without fabricated connections or recursion")
    let mixed = try team([
        ["id": "keeper", "name": "Completed parent", "task": "", "status": "completed", "parentKnown": true],
        ["id": "active-child", "name": "Active child", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "keeper"],
        ["id": "ready", "name": "Ready", "task": "", "status": "idle", "parentKnown": true],
        ["id": "finished", "name": "Finished", "task": "", "status": "completed", "parentKnown": true],
        ["id": "stopped", "name": "Stopped", "task": "", "status": "cancelled", "parentKnown": true, "parentAgentID": "finished"],
        ["id": "failed", "name": "Failed", "task": "", "status": "failed", "parentKnown": true, "parentAgentID": "stopped"],
        ["id": "old-unknown", "name": "Old unknown", "task": "", "status": "completed"]
    ], running: 1, idle: 1)
    let activeHierarchy = SubagentHierarchy(agents: mixed.agents, hidingInactive: true)
    let compactIdle = SubagentHierarchy(agents: mixed.agents, hidingInactive: true, hidingIdle: true)
    check(compactIdle.roots.isEmpty && compactIdle.unlinked.map(\.id) == ["active-child"] &&
          compactIdle.idle.map(\.id) == ["ready"] && compactIdle.hidden.count == 5,
          "Idle helpers group separately from ended helpers without hiding running descendants")
    let mostlyIdle = try team((0..<20).map { index -> [String: Any] in
        ["id": "helper-\(index)", "name": "Helper \(index)", "task": "",
         "status": index == 0 ? "running" : "idle", "parentKnown": true]
    }, running: 1, idle: 19)
    let idleCollapsed = SubagentHierarchy(agents: mostlyIdle.agents, hidingInactive: true, hidingIdle: true)
    check(idleCollapsed.roots.map(\.id) == ["helper-0"] && idleCollapsed.idle.count == 19 &&
          idleCollapsed.children.isEmpty && idleCollapsed.unlinked.isEmpty && idleCollapsed.hidden.isEmpty,
          "One running and nineteen idle helpers need only main, running helper and one idle group")
    check(SubagentHierarchy(agents: mostlyIdle.agents, hidingInactive: true).roots.count == 20,
          "Expanding idle helpers restores every real root")
    let idleParent = try team([
        ["id": "parent", "name": "Parent", "task": "", "status": "idle", "parentKnown": true],
        ["id": "child", "name": "Child", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "parent"]
    ], running: 1, idle: 1)
    check(SubagentHierarchy(agents: idleParent.agents, hidingIdle: true).unlinked.map(\.id) == ["child"] &&
          SubagentHierarchy(agents: idleParent.agents).children["parent"]?.map(\.id) == ["child"],
          "Collapsing an idle parent never hides its running child or invents a main-agent connection")
    let resumedIdle = try team([
        ["id": "parent", "name": "Parent", "task": "", "status": "running", "parentKnown": true],
        ["id": "child", "name": "Child", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "parent"]
    ], running: 2, idle: 0)
    let resumedHierarchy = SubagentHierarchy(agents: resumedIdle.agents, hidingIdle: true)
    check(resumedHierarchy.idle.isEmpty && resumedHierarchy.roots.map(\.id) == ["parent"] &&
          resumedHierarchy.children["parent"]?.map(\.id) == ["child"],
          "Resumed helpers automatically leave the idle group and regain their actual edges")
    check(activeHierarchy.roots.map(\.id) == ["ready"], "Idle helpers remain available in the active org chart")
    check(activeHierarchy.unlinked.map(\.id) == ["active-child"] && activeHierarchy.children.isEmpty,
          "A child of an inactive parent stays visible without a false connection to main")
    check(activeHierarchy.hidden.map(\.id) == ["keeper", "finished", "stopped", "failed", "old-unknown"],
          "All inactive agents belong in a separate block, including inactive parents of active children")
    let deep = try team((0..<100).map { index -> [String: Any] in
        var agent: [String: Any] = ["id": "deep-\(index)", "name": "Deep \(index)", "task": "",
                                   "status": index == 99 ? "running" : "completed", "parentKnown": true]
        if index > 0 { agent["parentAgentID"] = "deep-\(index - 1)" }
        return agent
    })
    let deepActive = SubagentHierarchy(agents: deep.agents, hidingInactive: true)
    check(deepActive.hidden.count == 99 && deepActive.unlinked.map(\.id) == ["deep-99"],
          "Hidden ancestor chains never become invented connections or visible inactive tiles")
    let activeLinked = SubagentHierarchy(agents: linked.agents, hidingInactive: true)
    check(activeLinked.children["lead"]?.map(\.id) == ["nested"] && activeLinked.unlinked.count == 4,
          "Active-only filtering preserves exact safe edges and rejects cyclic relationships")
    let reactivated = try team([
        ["id": "finished", "name": "Finished", "task": "", "status": "completed", "parentKnown": true],
        ["id": "stopped", "name": "Stopped", "task": "", "status": "cancelled", "parentKnown": true, "parentAgentID": "finished"],
        ["id": "failed", "name": "Resumed", "task": "", "status": "running", "parentKnown": true, "parentAgentID": "stopped"]
    ])
    check(SubagentHierarchy(agents: reactivated.agents, hidingInactive: true).unlinked.map(\.id) == ["failed"],
          "A resumed helper returns to the active chart without showing its inactive ancestors")
    teams.disconnect("parent")
    do {
        try teams.team("parent", snapshot: snapshot)
        preconditionFailure("Disconnected tasks must not be refreshed as live")
    } catch ProtocolError.stale {}
    teams.register(id: "parent", agent: "copilot", cwd: "/project")
    check(teams.sessions["parent"]?.team == nil, "A fresh connection must not inherit old running counts")
}
var workSession = SessionRecord(id: "work-summary", agent: "copilot", cwd: "/project")
try workSession.activity.receive(activity("work-action"))
check(workSession.workHeadline == "Last action: Run tests", "Idle must not be described as a currently running tool")
workSession.baseState = "working"
check(workSession.workHeadline == "Running: Run tests", "Working tool context should reach the overview")
workSession.connected = false
check(workSession.workHeadline.hasPrefix("Disconnected"), "Disconnected work must not imply current activity")

let discoveryRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let liveID = UUID().uuidString, staleID = UUID().uuidString
for (id, pid) in [(liveID, 42), (staleID, 99)] {
    let directory = discoveryRoot.appendingPathComponent(id)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data().write(to: directory.appendingPathComponent("inuse.\(pid).lock"))
}
let found = try CopilotDiscovery.sessions(in: discoveryRoot, livePIDs: [42])
check(found.map(\.id) == [liveID], "Only locks belonging to live Copilot processes may appear")
let metadataPath = discoveryRoot.appendingPathComponent(liveID).appendingPathComponent("workspace.yaml")
try Data("""
name: "Fix login: handle \\"expired\\" tokens"
cwd: /projects/accounts
summary: >-
  Repair expired login tokens
  without losing the user's work.
""".utf8).write(to: metadataPath)
let labeled = try CopilotDiscovery.sessions(in: discoveryRoot, livePIDs: [42])
var catalogRegistry = SessionRegistry()
// Catalog rejects linked parents, while macOS's temporaryDirectory may use /var.
let plainRoot = discoveryRoot.resolvingSymlinksInPath()
catalogRegistry.catalog(try CopilotDiscovery.catalog(in: plainRoot, livePIDs: []))
check(catalogRegistry.sessions[liveID]?.state == "saved", "Inactive chats must not appear as live connections")
catalogRegistry.register(id: "sdk-transport", agent: "copilot", cwd: "/projects/accounts")
catalogRegistry.title("sdk-transport", text: "Resumed", sourceSessionID: liveID)
check(catalogRegistry.sessions[liveID] == nil && catalogRegistry.sessions["sdk-transport"]?.sourceSessionID == liveID,
      "Resuming through a transport must merge its saved alias")
catalogRegistry.catalog(try CopilotDiscovery.catalog(in: plainRoot, livePIDs: [42]))
check(catalogRegistry.sessions["sdk-transport"]?.ownerPID == 42 && catalogRegistry.sessions[liveID] == nil,
      "Saved chats with live owners must become setup rows, not resume candidates")
catalogRegistry.disconnect("sdk-transport")
catalogRegistry.catalog(try CopilotDiscovery.catalog(in: plainRoot, livePIDs: []))
catalogRegistry.register(id: "second-sdk", agent: "copilot", cwd: "/projects/accounts")
catalogRegistry.title("second-sdk", text: "Resumed again", sourceSessionID: liveID)
check(catalogRegistry.sessions["sdk-transport"] == nil, "Repeated resume must merge the previous transport alias too")
registry.discover(labeled)
check(registry.sessions[liveID]?.name == "Fix login: handle \"expired\" tokens", "Discovery must use the real chat title, not its UUID")
check(registry.sessions[liveID]?.cwd == "/projects/accounts", "Discovery must include the project directory")
check(registry.sessions[liveID]?.synopsis == "Repair expired login tokens without losing the user's work.", "Folded YAML summaries must decode correctly")
registry.register(id: liveID, agent: "copilot", cwd: "/projects/accounts")
check(registry.sessions[liveID]?.name == "Fix login: handle \"expired\" tokens", "Attachment must preserve the saved title")
registry.disconnect(liveID)
registry.discover(found)
check(registry.sessions[liveID]?.state == "setup", "An existing terminal must not be presented as connected")
registry.discover([])
check(registry.sessions[liveID] == nil, "Exited unconnected sessions must disappear")
registry.discover(found)
registry.register(id: liveID, agent: "copilot", cwd: "/project")
registry.discover(found)
check(registry.sessions[liveID]?.connected == true, "Discovery cannot downgrade a connected extension")
check(registry.sessions[liveID]?.needsSetup == false, "The extension joins the discovered row rather than creating a duplicate")
registry.discover([])
check(registry.sessions[liveID]?.connected == true, "Scanning cannot remove connected sessions")
registry.discover(labeled)
try Data("name: [invalid\n".utf8).write(to: metadataPath)
let malformed = try CopilotDiscovery.sessions(in: discoveryRoot, livePIDs: [42])
check(malformed.first?.metadataError != nil, "Malformed metadata must surface an error, not remove the session")
registry.discover(malformed)
check(registry.sessions[liveID]?.name == "Fix login: handle \"expired\" tokens", "Bad metadata must not erase a known title")
var launcherRegistry = SessionRegistry()
launcherRegistry.discover(labeled)
launcherRegistry.register(id: "launcher-row", agent: "copilot", cwd: "/projects/accounts")
launcherRegistry.title("launcher-row", text: "", sourceSessionID: liveID)
launcherRegistry.discover(labeled)
check(launcherRegistry.sessions["launcher-row"]?.name == "Fix login: handle \"expired\" tokens", "SDK launcher rows must inherit their original saved chat title")
check(launcherRegistry.sessions.count == 1, "A launcher and its discovered session must not appear twice")
try FileManager.default.removeItem(at: discoveryRoot)
print("Native running-session discovery checks passed")

let context = RequestContext.fields(from: #"{"toolName":"shell","arguments":{"command":"echo hello\npwd","cwd":"/project"},"requiresApproval":true}"#)
check(context.contains { $0.label == "Arguments / Command" && $0.value == "echo hello\npwd" }, "Commands must be readable and retain all lines")
check(context.contains { $0.label == "Requires Approval" && $0.value == "Yes" }, "Context booleans need human-readable values")
check(RequestContext.fields(from: "A long plain-text explanation").first?.value == "A long plain-text explanation", "Plain context must remain intact")
check(RequestContext.fields(from: #"{"type":"object","properties":{"choice":{"type":"string"}}}"#, isQuestion: true).isEmpty, "Form schemas must not be dumped under already-rendered questions")
let commandContext = RequestContext.fields(from: #"{"kind":"commands","assistedApproval":{"metadata":"runtime-only"},"commandIdentifiers":["npm"],"fullCommandText":"npm test\nnpm run build","canOfferSessionApproval":true}"#)
check(commandContext.first?.label == "Full Command Text", "The actual command must come before runtime metadata")
check(commandContext.first?.presentation == .code && commandContext.first?.displayLabel == "Command", "Commands need code formatting and a useful label")
check(commandContext.filter(\.isDecisionDetail).count == 1, "Runtime identifiers must stay available without obscuring the command")
let uriContext = RequestContext.fields(from: #"{"toolName":"read_resource","serverName":"docs","arguments":{"debug":false,"uri":"docs://reference/auth?version=2#examples"}}"#)
check(uriContext.first?.value == "docs://reference/auth?version=2#examples",
      "The exact requested URI must precede tool metadata and secondary arguments")
let resourceContext = RequestContext.fields(from: #"{"requestSandboxBypass":true,"arguments":{"resourceURI":["https://example.org/a%2Fb?x=1&y=2","file:///project/notes.txt"]},"toolName":"read_resource"}"#)
check(resourceContext.first?.presentation == .warning, "Prominent resource targets must not outrank explicit warnings")
check(resourceContext.dropFirst().prefix(2).map(\.value) == ["https://example.org/a%2Fb?x=1&y=2", "file:///project/notes.txt"],
      "Nested URI arrays must preserve every exact scheme, path, query and fragment")
let warningContext = RequestContext.fields(from: #"{"fullCommandText":"echo example","requestSandboxBypass":true,"requestSandboxBypassReason":"Network policy blocked this command","managedApprovalRequired":true}"#)
check(warningContext.first?.label != "Full Command Text", "Explicit policy and sandbox warnings must precede the command")
check(warningContext.filter { $0.presentation == .warning }.count == 3, "Keep every supplied policy and bypass warning prominent")
let editContext = RequestContext.fields(from: #"{"file_path":"/project/main.ts","old_string":"before\n","new_string":"after\n","diff":"--- a/main.ts\n+++ b/main.ts\n-before\n+after"}"#)
check(editContext.first?.value == "/project/main.ts", "File changes must identify the affected path")
check(editContext.first(where: { $0.presentation == .diff })?.value.hasSuffix("+after") == true, "Supplied diff content must be retained exactly")
check(editContext.first(where: { $0.displayLabel == "Text to replace" })?.value == "before\n", "Replacement snippets must not be mislabeled as whole files")
let legacyClaude = RequestContext.fields(from: "Approval required for this command.\n\n{\"command\":\"npm test\"}")
check(legacyClaude.contains { $0.displayLabel == "Permission reason" && $0.value == "Approval required for this command." },
      "Existing Claude reason-plus-JSON payloads must keep the reason readable")
check(legacyClaude.contains { $0.label == "Command" && $0.presentation == .code && $0.value == "npm test" },
      "Existing Claude commands must render as code, not embedded JSON")
print("Native readable-context checks passed")

let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let description = SessionDescription(text: "Repairs login validation.", model: "claude-haiku-4.5", generatedAt: Date())
try DescriptionCache.save([liveID: description], in: cacheRoot)
let cachedDescriptions = try DescriptionCache.load(from: cacheRoot)
check(cachedDescriptions[liveID]?.text == description.text, "Descriptions must survive app restarts")
let cacheMode = try FileManager.default.attributesOfItem(atPath: cacheRoot.appendingPathComponent("descriptions.json").path)[.posixPermissions] as? NSNumber
check(cacheMode?.intValue == 0o600, "AI descriptions must be saved privately")
let longDescriptions = Dictionary(uniqueKeysWithValues: (0..<200).map {
    (String($0), SessionDescription(text: String(repeating: "Complete summary. ", count: 330), model: "fixture-haiku",
                                   generatedAt: Date(timeIntervalSince1970: Double($0))))
})
try DescriptionCache.save(longDescriptions, in: cacheRoot)
let boundedDescriptions = try DescriptionCache.load(from: cacheRoot)
check(boundedDescriptions.count < 200 && boundedDescriptions["199"]?.text == longDescriptions["199"]?.text && boundedDescriptions["0"] == nil,
      "Larger summaries must evict the oldest whole records before exceeding the cache's reload bound")
try FileManager.default.removeItem(at: cacheRoot)
print("Native description-cache checks passed")

let runnerRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: runnerRoot, withIntermediateDirectories: true)
let helper = runnerRoot.appendingPathComponent("summary-fixture.js")
let fullSummary = String(repeating: "Complete summary sentence. ", count: 50).trimmingCharacters(in: .whitespaces)
try Data("""
setTimeout(() => process.stdout.write(JSON.stringify({text:"Complete summary sentence. ".repeat(50).trim(),model:"fixture-haiku"}) + "\\n"), 40);
""".utf8).write(to: helper)
let runner = DescriptionRunner()
var result: Result<SessionDescription, Error>?
try runner.run(sessionID: liveID, script: helper) { result = $0 }
do {
    try runner.run(sessionID: liveID, script: helper) { _ in }
    preconditionFailure("A second summary must not run concurrently")
} catch ProtocolError.invalid {}
let deadline = Date().addingTimeInterval(5)
while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
check(result != nil, "Summary helper must finish without blocking the UI")
let generated = try result!.get()
check(generated.text == fullSummary && !runner.isRunning, "Full summaries longer than 240 characters must reach the UI")
let unicodeSummary = Array(repeating: String(repeating: "\u{6F22}", count: 29), count: 190).joined(separator: " ")
try Data(#"process.stdout.write(JSON.stringify({text:("\u6f22".repeat(29)+" ").repeat(190).trim(),model:"fixture-haiku"}));"#.utf8).write(to: helper)
result = nil
try runner.run(sessionID: liveID, script: helper) { result = $0 }
let unicodeDeadline = Date().addingTimeInterval(5)
while result == nil && Date() < unicodeDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
let generatedUnicode = try result?.get()
check(generatedUnicode?.text == unicodeSummary, "Valid Unicode summaries must not fail the output byte cap")
try Data("process.stderr.write('Fixture login failure'); process.exit(1);".utf8).write(to: helper)
result = nil
try runner.run(sessionID: liveID, script: helper) { result = $0 }
while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
guard case .failure(let runnerError) = result else { preconditionFailure("A failed helper must not report success") }
check(runnerError.localizedDescription.contains("Fixture login failure"), "Helper errors must be actionable")
try FileManager.default.removeItem(at: runnerRoot)
print("Native on-demand process checks passed")

var controlled = SessionRecord(id: "controlled", agent: "copilot", cwd: "/project")
var controls = SteeringWorkspace()
do {
    _ = try controls.begin(session: controlled, action: "queue")
    preconditionFailure("Unadvertised steering cannot be used")
} catch ProtocolError.invalid {}
controlled.canSteer = true
do {
    let send = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
        "id": UUID().uuidString, "sessionID": controlled.id, "ticket": "fixture",
        "action": "send", "text": "Steer without stopping"
    ]))
    check(send.isValid, "Native control protocol must recognize explicit Send separately from Queue")
    check(send.successStatuses == ["submitted", "received"], "Send acceptance is not a queued or consumed turn")
    var registry = SessionRegistry()
    registry.register(id: "immediate", agent: "copilot", cwd: "/synthetic")
    registry.capabilities("immediate", steering: true, autoYes: false)
    var workspace = SteeringWorkspace()
    var authority = MobileWorkspace()
    var session = registry.sessions["immediate"]!
    workspace.setDraft("Current direction", sessionID: session.id)
    check(workspace.unavailableReason(session: session, agentID: nil, action: "send") != nil,
          "Old extensions must not be mistaken for immediate steering support")
    let oldTicket = authority.ticket(for: session)
    registry.capabilities("immediate", steering: true, autoYes: false, steeringImmediate: true)
    session = registry.sessions["immediate"]!
    check(authority.ticket(for: session) != oldTicket, "Immediate capability changes invalidate phone command authority")
    let command = try workspace.begin(session: session, action: "send")
    workspace.update(sessionID: session.id, commandID: command, status: "queued", text: "Wrong mode")
    check(workspace.receipt(sessionID: session.id, commandID: command)?.status == "sending", "Send cannot accept a queue ACK")
    workspace.setDraft("Newer direction", sessionID: session.id)
    workspace.update(sessionID: session.id, commandID: command, status: "submitted", text: "Awaiting consumption")
    check(workspace.receipt(sessionID: session.id, commandID: command)?.status == "submitted" &&
          workspace.draft(sessionID: session.id) == "Newer direction", "Submitted is unconsumed and preserves newer native text")
    workspace.update(sessionID: session.id, commandID: command, status: "received", text: "Consumed")
    workspace.update(sessionID: session.id, commandID: command, status: "submitted", text: "Late acceptance")
    check(workspace.receipt(sessionID: session.id, commandID: command)?.status == "received", "Early consumption cannot regress")
    let pending = try workspace.begin(session: session, action: "send", phoneText: "Phone direction")
    workspace.update(sessionID: session.id, commandID: pending, status: "submitted", text: "Submitted")
    check(workspace.draft(sessionID: session.id) == "Newer direction", "Phone Send must not clear a Mac draft")
    workspace.disconnect(session.id)
    check(workspace.receipt(sessionID: session.id, commandID: pending)?.status == "unknown", "Disconnect fences unconsumed steering")
    check(workspace.unavailableReason(session: session, agentID: "child", action: "send") != nil,
          "Main Send must not silently target a helper")
    registry.capabilities("immediate", steering: true, autoYes: false)
    check(registry.sessions["immediate"]?.canSendImmediately == false, "A legacy capability update revokes immediate Send")
    registry.capabilities("immediate", steering: true, autoYes: false, steeringImmediate: true)
    registry.disconnect("immediate")
    check(registry.sessions["immediate"]?.canSendImmediately == false, "Disconnect revokes immediate capability")
}
controlled.canAutoYes = true
controls.drafts[controlled.id] = "Keep the public API unchanged"
let commandID = try controls.begin(session: controlled, action: "queue")
controls.update(sessionID: controlled.id, commandID: "wrong", status: "received", text: "Wrong session")
check(controls.receipts[controlled.id]?.status == "sending", "Only the matching control receipt can resolve delivery")
controls.update(sessionID: controlled.id, commandID: commandID, status: "received", text: "Received")
controls.update(sessionID: controlled.id, commandID: commandID, status: "queued", text: "Late acknowledgment")
check(controls.receipts[controlled.id]?.status == "received", "Queue acknowledgments must not replace receipt confirmation")
check(controls.drafts[controlled.id] == "", "Acknowledged drafts clear only after acceptance")
controls.drafts[controlled.id] = "Next direction"
_ = try controls.begin(session: controlled, action: "queue")
controls.disconnect(controlled.id)
check(controls.receipts[controlled.id]?.status == "unknown", "Lost delivery must not look successful")
check(controls.drafts[controlled.id] == "Next direction", "Unknown delivery must preserve the draft")
var automation = SessionAutomation()
let broadPermission = try JSONDecoder().decode(AgentRequest.self, from: Data("""
{"id":"broad","kind":"permission","title":"Allow shell?","detail":"touch file","autoEligible":false,"sessionAutoEligible":true,"questions":[]}
""".utf8))
check(automation.scope(for: broadPermission, session: controlled, safeEnabled: true, muted: false) == nil, "Broad Auto-yes starts off")
try automation.setEnabled(true, for: controlled)
check(automation.scope(for: broadPermission, session: controlled, safeEnabled: false, muted: false) == "session", "Explicit session mode can approve eligible permissions")
check(automation.scope(for: request, session: controlled, safeEnabled: true, muted: false) == nil, "Auto-yes must never answer questions")
automation.disable(controlled.id)
check(automation.scope(for: broadPermission, session: controlled, safeEnabled: true, muted: false) == nil, "Disconnect/stop disable broad approval")
try automation.setEnabled(true, for: controlled)
try automation.setDangerousEnabled(true, for: controlled)
check(!automation.enabled.contains(controlled.id) && automation.dangerous.contains(controlled.id), "Dangerous mode replaces normal session Auto-yes")
check(automation.scope(for: broadPermission, session: controlled, safeEnabled: false, muted: true) == "session", "Explicit dangerous mode uses only advertised tool eligibility")
check(automation.scope(for: request, session: controlled, safeEnabled: false, muted: false) == nil, "Dangerous mode must never invent question answers")
var otherControlled = SessionRecord(id: "different-session", agent: "copilot", cwd: "/fixture")
otherControlled.canAutoYes = true
check(automation.scope(for: broadPermission, session: otherControlled, safeEnabled: false, muted: false) == nil, "Dangerous opt-in must not affect another session")
try automation.setEnabled(true, for: controlled)
check(automation.dangerous.isEmpty && automation.enabled.contains(controlled.id), "Normal mode replaces dangerous mode")
try automation.setDangerousEnabled(true, for: controlled)
automation.disable(controlled.id)
check(automation.activeIDs.isEmpty, "Disconnect/stop clear both kinds of session approval")
print("Native steering and explicit Auto-yes checks passed")

var chat = SteeringWorkspace()
controlled.canChatWithSubagents = true
controlled.canStopSubagents = true
controlled.team = try JSONDecoder().decode(SubagentTeam.self, from: Data("""
{"agents":[{"id":"worker","name":"Reviewer","task":"Review changes","status":"idle"}],"runningCount":0,"idleCount":1,"truncated":false}
""".utf8))
chat.setDraft("Main message", sessionID: controlled.id)
chat.setDraft("Check edge cases", sessionID: controlled.id, agentID: "worker")
let childMessage = try chat.begin(session: controlled, action: "queue", agentID: "worker")
check(chat.history[controlled.id]?.last?.agentID == "worker", "Child messages retain their exact destination")
check(chat.draft(sessionID: controlled.id) == "Main message", "Child drafts cannot replace main drafts")
chat.update(sessionID: controlled.id, commandID: childMessage, status: "received", text: "Delivered")
let mainMessage = try chat.begin(session: controlled, action: "queue")
chat.update(sessionID: controlled.id, commandID: mainMessage, status: "queued", text: "Queued")
let stopChild = try chat.begin(session: controlled, action: "stop", agentID: "worker")
chat.update(sessionID: controlled.id, commandID: mainMessage, status: "received", text: "Consumed later")
check(chat.receipt(sessionID: controlled.id, commandID: mainMessage)?.status == "received",
      "A later main ACK must still resolve after a child control replaced the latest receipt")
check(chat.receipt(sessionID: controlled.id, commandID: stopChild)?.status == "sending", "ACKs cannot cross destinations")
chat.disconnect(controlled.id)
check(chat.receipt(sessionID: controlled.id, commandID: stopChild)?.status == "unknown", "Disconnect marks every unresolved target uncertain")
chat.setDraft("Do not redirect", sessionID: controlled.id, agentID: "missing")
do {
    _ = try chat.begin(session: controlled, action: "queue", agentID: "missing")
    preconditionFailure("An unknown child must never fall back to the main agent")
} catch ProtocolError.invalid {}
controlled.canChatWithSubagents = false
do {
    _ = try chat.begin(session: controlled, action: "queue", agentID: "worker")
    preconditionFailure("Old extensions must not accept child messages")
} catch ProtocolError.invalid {}
print("Native per-agent chat correlation checks passed")

var phoneChat = SteeringWorkspace()
controlled.canChatWithSubagents = true
phoneChat.setDraft("identical", sessionID: controlled.id)
phoneChat.setDraft("identical", sessionID: controlled.id, agentID: "worker")
let phoneMain = try phoneChat.begin(session: controlled, action: "queue", phoneText: "identical")
phoneChat.update(sessionID: controlled.id, commandID: phoneMain, status: "queued", text: "Queued")
let phoneChild = try phoneChat.begin(session: controlled, action: "queue", agentID: "worker", phoneText: "identical")
phoneChat.update(sessionID: controlled.id, commandID: phoneChild, status: "received", text: "Received")
check(phoneChat.draft(sessionID: controlled.id) == "identical" &&
      phoneChat.draft(sessionID: controlled.id, agentID: "worker") == "identical", "Phone ACKs preserve even identical native drafts")
let phoneStop = try phoneChat.begin(session: controlled, action: "stop", phoneText: "")
phoneChat.update(sessionID: controlled.id, commandID: phoneStop, status: "received", text: "Wrong action ACK")
check(phoneChat.receipt(sessionID: controlled.id, commandID: phoneStop)?.status == "sending", "Stop requires a genuine stopped ACK")

var phoneWorkspace = MobileWorkspace()
do {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".build/session-resume-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = "12345678-1234-4234-8234-123456789abc"
    let originalCLI = root.appendingPathComponent("original cli")
    try Data().write(to: originalCLI)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: originalCLI.path)
    let history = root.appendingPathComponent("copilot/session-state/" + id)
    try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
    let command = try TerminalSession.resumeCommand(id: id, cwd: root.path,
        copilotHome: root.appendingPathComponent("copilot"), executableURL: originalCLI, livePIDs: [])
    check(command.contains("--resume") && command.contains(id) && command.contains("original cli") && command.contains(root.path),
          "Resume command must use only the exact original UUID, cwd and chosen original CLI")
    try Data().write(to: history.appendingPathComponent("inuse.42.lock"))
    do {
        _ = try TerminalSession.resumeCommand(id: id, cwd: root.path,
            copilotHome: root.appendingPathComponent("copilot"), executableURL: originalCLI, livePIDs: [42])
        preconditionFailure("Even an owner with no decoded metadata must block a duplicate launch")
    } catch TerminalSessionError.activeOwner(let pid) { check(pid == 42, "Exact live owner is retained") }
    let claude = root.appendingPathComponent("claude/projects/project")
    try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    let transcript = claude.appendingPathComponent(id + ".jsonl")
    try Data().write(to: transcript)
    let claudeCommand = try TerminalSession.resumeClaudeCommand(id: id, cwd: root.path,
        home: root.appendingPathComponent("claude"), executableURL: originalCLI, livePIDs: [])
    check(claudeCommand.contains("CLAUDE_CONFIG_DIR=") && claudeCommand.contains(id) && claudeCommand.contains("original cli"),
          "Claude resume preserves its own original history and executable")
    check(FileManager.default.fileExists(atPath: transcript.path), "Resume preparation never deletes history")
}
do {
    var authority = MobileWorkspace()
    var saved = SessionRecord(id: "saved", agent: "copilot", cwd: "/synthetic")
    saved.connected = false; saved.isSaved = true
    let value = MobileSessionActions(session: saved, appearance: SessionAppearance(), editable: true,
        removable: true, resumable: true, resumeStatus: "available", resumeDetail: "", moveUp: nil, moveDown: "peer")
    let metadata = authority.sessionActions(value, for: saved)
    var payload: [String: Any] = ["id": UUID().uuidString, "sessionID": saved.id,
        "ticket": authority.ticket(for: saved), "sessionTicket": metadata.ticket,
        "action": "set_session_color", "text": "", "rgb": 0xFFFFFF]
    func decode(_ data: [String: Any]) throws -> MobileControl {
        try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: data))
    }
    let color = try decode(payload)
    check(color.isValid, "RGB white must remain a full unsigned 24-bit integer")
    try authority.reserveSessionAction(color, session: saved, metadata: metadata)
    do {
        try authority.reserveSessionAction(color, session: saved, metadata: metadata)
        preconditionFailure("A reserved session action must not be replayed")
    } catch {}
    for bad: Any in ["16777215", true, -1, 0x1000000, 1.5, NSNull()] {
        payload["rgb"] = bad
        do {
            let malformed = try decode(payload)
            check(!malformed.isValid, "Reject malformed RGB instead of coercing it")
        } catch {}
    }
    payload["id"] = UUID().uuidString; payload["rgb"] = 1
    payload["agentID"] = "child"
    let subagentColor = try decode(payload)
    check(!subagentColor.isValid, "Session colors must never address runtime subagents")
    payload.removeValue(forKey: "agentID"); payload.removeValue(forKey: "rgb")
    payload["action"] = "remove_session"
    saved.connected = true
    do {
        try authority.reserveSessionAction(decode(payload), session: saved, metadata: metadata)
        preconditionFailure("A reconnected row must not be removed")
    } catch {}
    check(SessionAppearance.choices.count == 20 && Set(SessionAppearance.choices) == Set(SessionAppearance.names.keys),
          "Native and phone named color catalogs must share all twenty existing choices")
}
let newPolicyControl = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString, "sessionID": controlled.id, "ticket": "workspace",
    "action": "dangerous_auto_yes", "text": "", "enabled": true, "policyTicket": "policy",
    "offTicket": "00000000-0000-8000-8000-000000000001"
]))
check(newPolicyControl.isValid, "Phone Dangerous Auto-yes must be a typed session policy operation")
let legacyPolicyControl = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString, "sessionID": controlled.id, "ticket": "workspace",
    "action": "dangerous_auto_yes", "text": "", "enabled": true, "policyTicket": "policy"
]))
check(!legacyPolicyControl.isValid, "Legacy clients must not enable without bounded Off authority")
var policyAuthority = SessionAutomation()
var policyWorkspace = MobileWorkspace()
var policySession = controlled
policySession.canSteer = false
policySession.canAutoYes = true
let chatGeneration = policyWorkspace.ticket(for: policySession)
let firstPolicy = policyAuthority.policy(for: policySession)
func policyRequest(_ ticket: String, enabled: Bool = true, target: String? = nil, id: String = UUID().uuidString) throws -> MobileControl {
    var value: [String: Any] = ["id": id, "sessionID": policySession.id, "ticket": chatGeneration,
                              "action": "dangerous_auto_yes", "text": "", "enabled": enabled, "policyTicket": ticket,
                              "offTicket": firstPolicy.offTicket]
    if let target { value["agentID"] = target }
    return try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: value))
}
let delayedEnable = try policyRequest(firstPolicy.ticket)
check(policyWorkspace.accepts(delayedEnable, session: policySession, policy: firstPolicy), "Native auto capability must not require steering")
let helperPolicyRequest = try policyRequest(firstPolicy.ticket, target: "helper")
check(!policyWorkspace.accepts(helperPolicyRequest, session: policySession, policy: firstPolicy), "Session policy must reject helper targets")
check(!policyWorkspace.accepts(delayedEnable, session: otherControlled, policy: firstPolicy), "Policy cannot cross sessions")
try policyWorkspace.reserve(delayedEnable, session: policySession, policy: firstPolicy)
do {
    try policyWorkspace.reserve(try policyRequest(firstPolicy.ticket, enabled: false, id: delayedEnable.id.lowercased()), session: policySession, policy: firstPolicy)
    check(false, "Policy UUID cannot be reused with changed payload or case")
} catch {}
policyAuthority.disable(policySession.id)
let newerOff = policyAuthority.policy(for: policySession)
check(newerOff.ticket != firstPolicy.ticket && newerOff.revision > firstPolicy.revision, "Even already-Off must retire reviewed enables")
check(!policyWorkspace.accepts(delayedEnable, session: policySession, policy: newerOff), "Delayed enable must not reactivate after newer Mac Off")
check(policyWorkspace.ticket(for: policySession) == chatGeneration, "Policy revisions must preserve ordinary chat tickets and drafts")
try policyAuthority.setDangerousEnabled(true, for: policySession)
policyWorkspace.invalidate()
check(policyAuthority.dangerous.contains(policySession.id), "Phone transport disconnect must not disable the Mac-owned policy")
let onPolicy = policyAuthority.policy(for: policySession)
var urgentWorkspace = MobileWorkspace()
let urgentTicket = urgentWorkspace.ticket(for: policySession)
let urgentOffData = try JSONSerialization.data(withJSONObject: [
    "id": newerOff.offTicket, "sessionID": policySession.id, "ticket": urgentTicket, "action": "dangerous_auto_yes",
    "enabled": false, "policyTicket": firstPolicy.ticket, "offTicket": newerOff.offTicket, "text": ""
])
let currentOff = try JSONDecoder().decode(MobileControl.self, from: urgentOffData)
check(urgentWorkspace.accepts(currentOff, session: policySession, policy: onPolicy), "Fresh exact-session Off must supersede an enable without waiting for its policy ticket")
try policyAuthority.setEnabled(true, for: policySession)
let normalPolicy = policyAuthority.policy(for: policySession)
check(!normalPolicy.enabled && normalPolicy.normalEnabled && normalPolicy.ticket != onPolicy.ticket, "Normal Auto-yes replaces and invalidates Dangerous mode")
var fullPolicyWorkspace = MobileWorkspace()
var fullPolicyAuthority = SessionAutomation()
var fullPolicySession = controlled
fullPolicySession.canSteer = true
fullPolicySession.canAutoYes = true
let fullPolicyWorkspaceTicket = fullPolicyWorkspace.ticket(for: fullPolicySession)
for _ in 0..<255 {
    let command = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
        "id": UUID().uuidString, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket, "action": "queue", "text": "synthetic"
    ]))
    try fullPolicyWorkspace.reserve(command, session: fullPolicySession)
}
let fullPolicyBeforeOn = fullPolicyAuthority.policy(for: fullPolicySession)
let fullPolicyEnable = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket,
    "action": "dangerous_auto_yes", "text": "", "enabled": true, "policyTicket": fullPolicyBeforeOn.ticket, "offTicket": fullPolicyBeforeOn.offTicket
]))
try fullPolicyWorkspace.reserve(fullPolicyEnable, session: fullPolicySession, policy: fullPolicyBeforeOn)
try fullPolicyAuthority.setDangerousEnabled(true, for: fullPolicySession)
let fullPolicyOn = fullPolicyAuthority.policy(for: fullPolicySession)
let fullPolicyOff = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": fullPolicyOn.offTicket, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket,
    "action": "dangerous_auto_yes", "text": "", "enabled": false, "policyTicket": fullPolicyOn.ticket, "offTicket": fullPolicyOn.offTicket
]))
do {
    try fullPolicyWorkspace.reserve(fullPolicyOff, session: fullPolicySession, policy: fullPolicyOn)
} catch {
    check(false, "Full native ordinary history must not strand urgent Off")
}
fullPolicyAuthority.disable(fullPolicySession.id)
for _ in 0..<300 {
    try fullPolicyAuthority.setDangerousEnabled(true, for: fullPolicySession)
    let active = fullPolicyAuthority.policy(for: fullPolicySession)
    let stop = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
        "id": active.offTicket, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket,
        "action": "dangerous_auto_yes", "text": "", "enabled": false, "policyTicket": active.ticket, "offTicket": active.offTicket
    ]))
    try fullPolicyWorkspace.reserve(stop, session: fullPolicySession, policy: active)
    do {
        try fullPolicyWorkspace.reserve(stop, session: fullPolicySession, policy: active)
        check(false, "One Off epoch must never dispatch twice")
    } catch {}
    fullPolicyAuthority.disable(fullPolicySession.id)
}
let lastOffPolicy = fullPolicyAuthority.policy(for: fullPolicySession)
check(!fullPolicyWorkspace.accepts(fullPolicyOff, session: fullPolicySession, policy: lastOffPolicy),
      "Retired native Off payload must stay invalid after hundreds of epochs")
let reusedOffID = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": fullPolicyOff.id, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket, "action": "queue", "text": "changed"
]))
check(!reusedOffID.isValid, "Retired Off UUID cannot change into an ordinary command")
let mismatchedOffID = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": fullPolicyOff.id, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket,
    "action": "dangerous_auto_yes", "text": "", "enabled": false, "policyTicket": lastOffPolicy.ticket, "offTicket": lastOffPolicy.offTicket
]))
check(!mismatchedOffID.isValid, "Retired Off UUID cannot acquire a fresh epoch by changing its payload")
var unsupportedOffSession = fullPolicySession
unsupportedOffSession.canAutoYes = false
check(!fullPolicyWorkspace.accepts(fullPolicyOff, session: unsupportedOffSession, policy: fullPolicyOn),
      "Dedicated Off never bypasses native capability loss")
unsupportedOffSession = fullPolicySession
unsupportedOffSession.connected = false
check(!fullPolicyWorkspace.accepts(fullPolicyOff, session: unsupportedOffSession, policy: fullPolicyOn),
      "Dedicated Off never bypasses provider disconnect")
let normalStillFull = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString, "sessionID": fullPolicySession.id, "ticket": fullPolicyWorkspaceTicket, "action": "queue", "text": "synthetic"
]))
do {
    try fullPolicyWorkspace.reserve(normalStillFull, session: fullPolicySession)
    check(false, "Off must not evict ordinary UUID history")
} catch {}
check(fullPolicyWorkspace.ticket(for: fullPolicySession) == fullPolicyWorkspaceTicket, "Off epochs never rotate chat/draft tickets")
let phoneTicket = phoneWorkspace.ticket(for: controlled)
check(phoneWorkspace.ticket(for: controlled) == phoneTicket, "Unchanged workspace retains its generation")
controlled.workRevision = UUID()
check(phoneWorkspace.ticket(for: controlled) != phoneTicket, "New runtime work invalidates old phone tickets")
let capabilityTicket = phoneWorkspace.ticket(for: controlled)
controlled.canStopSubagents = false
check(phoneWorkspace.ticket(for: controlled) != capabilityTicket, "Capability changes invalidate pending phone controls")
let beforeSleep = phoneWorkspace.ticket(for: controlled)
phoneWorkspace.invalidate()
check(phoneWorkspace.ticket(for: controlled) != beforeSleep, "Sleep and mobile restarts invalidate phone generations")
controlled.canStopSubagents = true
let phoneStopRequest = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString, "sessionID": controlled.id, "ticket": phoneWorkspace.ticket(for: controlled),
    "action": "stop", "agentID": "worker", "text": ""
]))
try phoneWorkspace.reserve(phoneStopRequest, session: controlled)
do {
    try phoneWorkspace.reserve(phoneStopRequest, session: controlled)
    preconditionFailure("Duplicate private phone controls must never dispatch twice")
} catch ProtocolError.stale {}
var stoppedPhoneSession = controlled
stoppedPhoneSession.team = try JSONDecoder().decode(SubagentTeam.self, from: Data("""
{"agents":[{"id":"worker","name":"Reviewer","task":"Review changes","status":"cancelled"}],"runningCount":0,"idleCount":0,"truncated":false}
""".utf8))
check(!phoneWorkspace.accepts(phoneStopRequest, session: stoppedPhoneSession), "Ended targets reject new phone controls")
check(phoneWorkspace.isCurrent(phoneStopRequest, session: stoppedPhoneSession), "A stop's own ended-team event must not invalidate its exact pending ACK")
var largePhoneSession = controlled
for i in 0..<12 {
    let encodedEntry = try JSONSerialization.data(withJSONObject: [
        "id": "phone-large-\(i)", "kind": "assistant", "title": "Exact record", "detail": String(repeating: "\u{0001}", count: 40000),
        "status": "complete", "timestamp": "2026-11-15T00:00:00Z"
    ])
    try largePhoneSession.activity.receive(JSONDecoder().decode(ActivityEntry.self, from: encodedEntry))
}
let boundedPhoneDetail = try phoneWorkspace.detail(session: largePhoneSession, controls: [])
let boundedObject = try JSONSerialization.jsonObject(with: boundedPhoneDetail) as! [String: Any]
check(boundedPhoneDetail.count <= 1_048_576 && boundedObject["truncated"] as? Bool == true, "Encoded phone details drop whole old records below the pipe limit")
check((boundedObject["activity"] as! [[String: Any]]).allSatisfy { ($0["detail"] as? String)?.count == 40000 }, "Transport must never trim exact transcript field contents")
var boundedPhoneHistory = SteeringWorkspace()
for _ in 0..<101 {
    let id = try boundedPhoneHistory.begin(session: controlled, action: "queue", phoneText: "Synthetic message")
    boundedPhoneHistory.update(sessionID: controlled.id, commandID: id, status: "received", text: "Received")
}
check(boundedPhoneHistory.truncatedHistory.contains(controlled.id), "Evicted old native controls must be explicitly marked truncated on the phone")
for _ in 0..<255 {
    let request = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
        "id": UUID().uuidString, "sessionID": controlled.id, "ticket": phoneWorkspace.ticket(for: controlled), "action": "queue", "text": "bounded"
    ]))
    try phoneWorkspace.reserve(request, session: controlled)
}
let saturatedPhoneRequest = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: [
    "id": UUID().uuidString, "sessionID": controlled.id, "ticket": phoneWorkspace.ticket(for: controlled), "action": "queue", "text": "bounded"
]))
do {
    try phoneWorkspace.reserve(saturatedPhoneRequest, session: controlled)
    preconditionFailure("Native phone safety cache must reject new work rather than evict uncertain current-generation IDs")
} catch ProtocolError.oversized {}
controlled.workRevision = UUID()
check(!phoneWorkspace.accepts(saturatedPhoneRequest, session: controlled), "Old generations remain rejected after bounded safety history is retired")

var management = SteeringWorkspace()
let creation = SubagentCreation(name: "Reviewer", agentType: "general-purpose", prompt: "Review edge cases")
do {
    _ = try management.begin(session: controlled, action: "create_subagent", creation: creation)
    preconditionFailure("An old extension must not allow subagent creation")
} catch ProtocolError.invalid {}
controlled.canCreateSubagents = true
controlled.canRemoveSubagents = true
controlled.subagentTypes = ["general-purpose"]
management.setDraft("Keep main draft", sessionID: controlled.id)
let created = try management.begin(session: controlled, action: "create_subagent", creation: creation)
check(management.receipt(sessionID: controlled.id, commandID: created)?.message == creation.prompt,
      "Creation must use its own instructions without overwriting main chat")
do {
    _ = try management.begin(session: controlled, action: "create_subagent", creation: creation)
    preconditionFailure("Double-clicking create must not dispatch twice while awaiting acknowledgment")
} catch ProtocolError.invalid {}
management.update(sessionID: controlled.id, commandID: created, status: "received", text: "Wrong kind of ACK")
check(management.receipt(sessionID: controlled.id, commandID: created)?.status == "sending",
      "A generic chat ACK cannot claim an agent was created")
management.update(sessionID: controlled.id, commandID: created, status: "created", text: "Created")
check(management.receipt(sessionID: controlled.id, commandID: created)?.status == "created" &&
      management.draft(sessionID: controlled.id) == "Keep main draft",
      "Creation needs its own ACK and must preserve the main draft")
controlled.subagentModels = ["account-model"]
var mobileManagement = MobileWorkspace()
let managementOverview = try JSONSerialization.jsonObject(with: mobileManagement.overview(sessions: [controlled], colors: [:])) as! [String: Any]
let managementRow = (managementOverview["sessions"] as! [[String: Any]])[0]
check(managementRow["managementTicket"] as? String != nil, "Phone needs live management authority separate from chat")
let mobileCreationData: [String: Any] = ["id": UUID().uuidString, "sessionID": controlled.id,
    "ticket": managementRow["ticket"]!, "managementTicket": managementRow["managementTicket"] ?? "",
    "action": "create_subagent", "text": "", "creation": [
        "name": "Reviewer", "agentType": "general-purpose", "prompt": "Review exactly", "model": "account-model"]]
let mobileCreation = try JSONDecoder().decode(MobileControl.self, from: JSONSerialization.data(withJSONObject: mobileCreationData))
check(mobileManagement.accepts(mobileCreation, session: controlled), "Phone must route a typed live creation")
try mobileManagement.reserve(mobileCreation, session: controlled)
do { try mobileManagement.reserve(mobileCreation, session: controlled); preconditionFailure("Duplicate create must reject") }
catch ProtocolError.stale {}
let chatTicketBeforeCatalogChange = mobileManagement.ticket(for: controlled)
controlled.subagentModels = []
check(!mobileManagement.accepts(mobileCreation, session: controlled), "Changed catalogs invalidate reviewed creation")
check(mobileManagement.isCurrent(mobileCreation, session: controlled), "Changed catalogs must not invalidate a pending exact runtime result")
check(mobileManagement.ticket(for: controlled) == chatTicketBeforeCatalogChange, "Catalog refresh must not reset chat drafts or policy epochs")
var replacedManagementWorkspace = mobileManagement
var replacedManagementSession = controlled
replacedManagementSession.workRevision = UUID()
check(!replacedManagementWorkspace.isCurrent(mobileCreation, session: replacedManagementSession), "Replacement work still invalidates management correlation")
replacedManagementSession = controlled
replacedManagementSession.connected = false
check(!mobileManagement.isCurrent(mobileCreation, session: replacedManagementSession), "Disconnected management cannot correlate a result")
controlled.subagentModels = ["account-model"]
let selectedModel = try management.begin(session: controlled, action: "create_subagent",
    creation: SubagentCreation(name: "Model helper", agentType: "general-purpose", prompt: "Review", model: "account-model"))
check(management.receipt(sessionID: controlled.id, commandID: selectedModel)?.model == "account-model",
      "Explicit model selection must survive native command correlation")
management.update(sessionID: controlled.id, commandID: selectedModel, status: "created", text: "Created")
for invalid in [
    SubagentCreation(name: " ", agentType: "general-purpose", prompt: "Review"),
    SubagentCreation(name: "Reviewer", agentType: "missing", prompt: "Review"),
    SubagentCreation(name: "Reviewer", agentType: "general-purpose", prompt: " "),
    SubagentCreation(name: String(repeating: "x", count: 161), agentType: "general-purpose", prompt: "Review"),
    SubagentCreation(name: "Reviewer", agentType: "general-purpose", prompt: "Review", model: "unadvertised-model")
] {
    do {
        _ = try management.begin(session: controlled, action: "create_subagent", creation: invalid)
        preconditionFailure("Invalid creation fields must be rejected")
    } catch ProtocolError.invalid {}
}
do {
    _ = try management.begin(session: controlled, action: "remove_subagent", agentID: "worker")
    preconditionFailure("An idle helper must be stopped, not removed")
} catch ProtocolError.invalid {}
controlled.team = try JSONDecoder().decode(SubagentTeam.self, from: Data("""
{"agents":[{"id":"worker","name":"Reviewer","task":"Review changes","status":"cancelled"}],"runningCount":0,"idleCount":0,"truncated":false}
""".utf8))
let removed = try management.begin(session: controlled, action: "remove_subagent", agentID: "worker")
management.update(sessionID: controlled.id, commandID: removed, status: "removed", text: "Removed")
check(management.receipt(sessionID: controlled.id, commandID: removed)?.status == "removed" &&
      management.receipt(sessionID: controlled.id, commandID: removed)?.agentID == "worker",
      "Removal ACKs must name the exact ended helper and remain separate from Stop")
controlled.connected = false
do {
    _ = try management.begin(session: controlled, action: "create_subagent", creation: creation)
    preconditionFailure("Disconnected sessions must not create helpers")
} catch ProtocolError.invalid {}
print("Native subagent management checks passed")
var cleanupSession = SessionRecord(id: "idle-cleanup", agent: "copilot", cwd: "/fixture")
var cleanup = SteeringWorkspace()
check(cleanup.unavailableReason(session: cleanupSession, agentID: nil, action: "stop_idle_subagents") != nil,
      "Bulk cleanup requires a separately advertised runtime capability")
cleanupSession.canCleanupIdleSubagents = true
cleanupSession.team = try JSONDecoder().decode(SubagentTeam.self,
    from: Data(#"{"agents":[],"runningCount":0,"idleCount":0,"truncated":false}"#.utf8))
cleanup.setDraft("Keep the unsent main message", sessionID: cleanupSession.id)
let cleanupID = try cleanup.begin(session: cleanupSession, action: "stop_idle_subagents")
check(cleanup.receipt(sessionID: cleanupSession.id, commandID: cleanupID)?.message == "" &&
      cleanup.receipt(sessionID: cleanupSession.id, commandID: cleanupID)?.isManagement == true,
      "Cleanup must carry no message and must not appear as main-agent chat")
cleanup.update(sessionID: cleanupSession.id, commandID: cleanupID, status: "stopped", text: "Wrong main-stop acknowledgment")
check(cleanup.receipt(sessionID: cleanupSession.id, commandID: cleanupID)?.status == "sending",
      "Main-stop acknowledgments must not complete a cleanup")
cleanup.update(sessionID: cleanupSession.id, commandID: cleanupID, status: "cleaned", text: "Stopped 2; skipped 1")
check(cleanup.receipt(sessionID: cleanupSession.id, commandID: cleanupID)?.status == "cleaned" &&
      cleanup.draft(sessionID: cleanupSession.id) == "Keep the unsent main message" && !cleanupSession.stopped,
      "Cleanup must preserve the main agent and its draft")
for target in ["helper"] {
    do {
        _ = try cleanup.begin(session: cleanupSession, action: "stop_idle_subagents", agentID: target)
        preconditionFailure("Bulk cleanup must not accept an alternate target")
    } catch ProtocolError.invalid {}
}
cleanupSession.connected = false
check(cleanup.unavailableReason(session: cleanupSession, agentID: nil, action: "stop_idle_subagents") != nil,
      "Disconnected sessions must never accept cleanup")
var unsupportedCleanup = SessionRecord(id: "unsupported-cleanup", agent: "claude", cwd: "/fixture")
unsupportedCleanup.canCleanupIdleSubagents = true
unsupportedCleanup.team = cleanupSession.team
check(cleanup.unavailableReason(session: unsupportedCleanup, agentID: nil, action: "stop_idle_subagents") != nil,
      "Original Claude hooks cannot advertise a working cleanup control")
print("Native idle-cleanup correlation checks passed")

var managementCatalog = SessionRegistry()
managementCatalog.register(id: "catalog-session", agent: "copilot", cwd: "/fixture")
try managementCatalog.managementCapabilities("catalog-session", create: true, remove: true,
    types: ["general-purpose"], models: ["account-model"])
do {
    try managementCatalog.managementCapabilities("catalog-session", create: true, remove: true,
        types: ["general-purpose"], models: ["duplicate", "duplicate"])
    preconditionFailure("A malformed live model catalog must be rejected")
} catch ProtocolError.invalid {}
check(managementCatalog.sessions["catalog-session"]?.canCreateSubagents == false &&
      managementCatalog.sessions["catalog-session"]?.subagentModels.isEmpty == true,
      "Malformed catalogs must revoke stale creation choices rather than retain unsafe old capabilities")

// ClaudeDiscovery smoke tests
let claudeHome = FileManager.default.temporaryDirectory.appendingPathComponent("claude-test-\(UUID())")
try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: claudeHome) }

// runningPIDs returns a set (may be empty in CI)
let claudePIDs = try ClaudeDiscovery.runningPIDs()
assert(claudePIDs.allSatisfy { $0 > 0 }, "All Claude PIDs must be positive")

// sessions returns empty for empty dir
let noSessions = try ClaudeDiscovery.sessions(livePIDs: [9999999], home: claudeHome)
assert(noSessions.isEmpty, "sessions should be empty for empty home")

// catalog returns empty for empty dir
let noCatalog = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
assert(noCatalog.isEmpty, "catalog should be empty for empty home")

// Claude persists session names in custom-title records.
let projDir = claudeHome.appendingPathComponent("projects/abc123")
try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
let uuid = UUID().uuidString.lowercased()
let jsonlURL = projDir.appendingPathComponent("\(uuid).jsonl")
let lines = [
  #"{"cwd":"/tmp/myproject"}"#,
  #"{"type":"custom-title","customTitle":"My Test Project"}"#
].joined(separator: "\n")
try lines.write(to: jsonlURL, atomically: true, encoding: .utf8)
let cat = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
assert(cat.count == 1, "Should find 1 saved session")
assert(cat[0].title == "My Test Project", "Should use customTitle")
assert(cat[0].cwd == "/tmp/myproject", "Should read cwd")
print("ClaudeDiscovery: OK")

// SessionRegistry Claude support
var reg = SessionRegistry()
// discoverClaude creates a needsSetup entry
reg.discoverClaude([DiscoveredClaude(id: "test-id-123", pid: 999, cwd: "/tmp/proj")])
assert(reg.sessions["test-id-123"] != nil, "Should create entry")
assert(reg.sessions["test-id-123"]?.needsSetup == true, "Should be needsSetup")
assert(reg.sessions["test-id-123"]?.agent == "claude", "Should be claude agent")
// catalogClaude creates a saved entry
var reg2 = SessionRegistry()
let savedID = UUID().uuidString.lowercased()
reg2.catalogClaude([SavedClaude(id: savedID, title: "Test Project", cwd: "/tmp/p", lastActivity: nil)])
assert(reg2.sessions[savedID]?.isSaved == true, "Should be saved")
assert(reg2.sessions[savedID]?.title == "Test Project", "Should have title")
// capabilities() works for claude
reg2.register(id: "claude-sess", agent: "claude", cwd: "/tmp")
// register() sets connected = true by default
reg2.capabilities("claude-sess", steering: true, autoYes: false)
assert(reg2.sessions["claude-sess"]?.canSteer == true, "Claude session should allow capabilities")
print("SessionRegistry Claude: OK")

reg2.catalog([])
check(reg2.sessions[savedID]?.agent == "claude",
      "Refreshing Copilot history must not delete saved Claude sessions")
reg.discover([])
check(reg.sessions["test-id-123"]?.needsSetup == true,
      "Refreshing Copilot owners must not delete discovered Claude sessions")
reg2.discoverClaude([DiscoveredClaude(id: savedID, pid: 999, cwd: "/tmp/p")])
check(reg2.sessions[savedID]?.isSaved == false && reg2.sessions[savedID]?.needsSetup == true,
      "A running Claude session must not remain eligible for saved-session launch")

try """
{"cwd":"/tmp/myproject"}
{"type":"custom-title","customTitle":"My renamed Claude session"}
{"type":"ai-title","aiTitle":"Generated title"}
""".write(to: jsonlURL, atomically: true, encoding: .utf8)
let renamedClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(renamedClaude.first?.title == "My renamed Claude session",
      "Claude discovery must read actual custom-title records and preserve explicit names")
let claudeSessions = claudeHome.appendingPathComponent("sessions")
try FileManager.default.createDirectory(at: claudeSessions, withIntermediateDirectories: true)
let claudeOwner = claudeSessions.appendingPathComponent("999.json")
try Data(#"{"sessionId":"../../not-a-session","cwd":"/tmp"}"#.utf8).write(to: claudeOwner)
let malformedClaude = try ClaudeDiscovery.sessions(livePIDs: [999], home: claudeHome)
check(malformedClaude.isEmpty, "Claude discovery must reject non-UUID session identities")
try FileManager.default.removeItem(at: claudeOwner)
let linkedOwnerSource = claudeHome.appendingPathComponent("owner-source.json")
try Data("{\"sessionId\":\"\(uuid)\",\"cwd\":\"/tmp\"}".utf8).write(to: linkedOwnerSource)
try FileManager.default.createSymbolicLink(at: claudeOwner, withDestinationURL: linkedOwnerSource)
let linkedClaudeOwners = try ClaudeDiscovery.sessions(livePIDs: [999], home: claudeHome)
check(linkedClaudeOwners.isEmpty, "Claude discovery must not follow linked session metadata")
let linkedProject = claudeHome.appendingPathComponent("projects/linked")
try FileManager.default.createSymbolicLink(at: linkedProject, withDestinationURL: projDir)
let plainClaudeCatalog = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(plainClaudeCatalog.count == 1, "Claude history must not follow linked project directories")
try ("""
{"cwd":"/tmp/myproject"}
{"type":"custom-title","customTitle":"Keep the saved name"}

""" + String(repeating: #"{"type":"assistant","message":{"content":"fixture"}}"# + "\n", count: 1800))
    .write(to: jsonlURL, atomically: true, encoding: .utf8)
let longClaudeHistory = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(longClaudeHistory.first?.title == "Keep the saved name",
      "A saved Claude title must survive more than 64 KB of later conversation")
let metadataWriter = try FileHandle(forWritingTo: jsonlURL)
try metadataWriter.seekToEnd()
try metadataWriter.write(contentsOf: Data(("""
{"type":"custom-title","customTitle":"Later saved name"}

""" + String(repeating: #"{"type":"assistant","message":{"content":"fixture"}}"# + "\n", count: 1800)).utf8))
try metadataWriter.close()
let appendedClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(appendedClaude.first?.title == "Later saved name", "Incremental indexing must preserve the latest name in the middle of long history")
try Data(#"{"type":"ai-title","aiTitle":"Rewritten history"}"#.utf8).write(to: jsonlURL, options: .atomic)
let rewrittenClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(rewrittenClaude.first?.title == "Rewritten history", "Replacing a transcript must invalidate its old cached name")
let partialMetadataWriter = try FileHandle(forWritingTo: jsonlURL)
try partialMetadataWriter.seekToEnd()
try partialMetadataWriter.write(contentsOf: Data(("\n" + #"{"type":"custom-title","customTitle":"caf"#).utf8) + Data([0xc3]))
let partialClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(partialClaude.first?.title == "Rewritten history", "An incomplete UTF-8 record must not overwrite the last complete title")
try partialMetadataWriter.write(contentsOf: Data([0xa9]) + Data("\"}\n".utf8))
let completeClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(completeClaude.first?.title == "caf\u{00e9}", "An appended UTF-8 record must be reread from its complete line boundary")
try partialMetadataWriter.truncate(atOffset: 0)
let truncatedClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(truncatedClaude.first?.title == "", "Truncation must clear stale metadata")
try partialMetadataWriter.seek(toOffset: 0)
try partialMetadataWriter.write(contentsOf: Data(repeating: 120, count: 150_000))
_ = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
try partialMetadataWriter.write(contentsOf: Data(("\n" + #"{"type":"custom-title","customTitle":"After oversized line"}"# + "\n").utf8))
try partialMetadataWriter.close()
let recoveredClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(recoveredClaude.first?.title == "After oversized line", "Oversized partial records must not consume following valid metadata")
let unchangedClaude = try ClaudeDiscovery.catalog(home: claudeHome, livePIDs: [])
check(unchangedClaude.first?.title == "After oversized line", "Unchanged cached history must preserve metadata")

do {
    let resources = claudeHome.appendingPathComponent("setup-resources")
    let scripts = resources.appendingPathComponent("bridge/dist")
    try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
    let target = claudeHome.appendingPathComponent("configured home")
    let setupURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bridge/dist/setup.js")
    let encodedModule = String(decoding: try JSONEncoder().encode(setupURL.absoluteString), as: UTF8.self)
    let encodedTarget = String(decoding: try JSONEncoder().encode(target.path), as: UTF8.self)
    try Data("""
    if (process.argv[2] !== "setup-claude" || process.env.CLAUDE_CONFIG_DIR !== \(encodedTarget)) throw new Error("Wrong setup target");
    const { setupClaude } = await import(\(encodedModule));
    await setupClaude();
    """.utf8).write(to: scripts.appendingPathComponent("cli.js"))
    try Data().write(to: scripts.appendingPathComponent("claude-hook.js"))
    let snapshot = try AgentSetup.inspect(resources: resources, claudeHome: target)
    try AgentSetup.installClaude(snapshot)
    check(FileManager.default.fileExists(atPath: target.appendingPathComponent("settings.json").path),
          "Native Claude setup must use its displayed home through the shared installer")
    let installedSnapshot = try AgentSetup.inspect(resources: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                                                   claudeHome: target)
    check(AgentSetup.claudeHooksInstalled(installedSnapshot),
          "Native setup must recognize the exact command installed by the shared CLI")
}

do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notify-phone-" + UUID().uuidString)
    PhoneState.file = dir.appendingPathComponent("phone.json")
    PhoneState.write(timezone: "Asia/Kolkata", now: Date(timeIntervalSince1970: 0))
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: PhoneState.file)) as? [String: String]
    check(json?["timezone"] == "Asia/Kolkata" && json?["updatedAt"] == "1970-01-01T00:00:00Z", "phone.json holds the zone and time")
    try FileManager.default.removeItem(at: dir)
}

do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notify-kill-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    KillSwitch.personasDirectory = dir
    let marker = dir.appendingPathComponent("called")
    let command = KillSwitch.command(persona: "ops-bot")
    check(command.path == dir.appendingPathComponent("ops-bot/stop").path, "Stop command lives at personas/<slug>/stop")
    check(!KillSwitch.isAvailable(persona: "ops-bot"), "Persona without a stop file is not stoppable")
    try FileManager.default.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\necho \"argc=$#\" > \"\(marker.path)\"\n".utf8).write(to: command)
    check(!KillSwitch.isAvailable(persona: "ops-bot"), "Persona with a non-executable stop file is not stoppable")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
    check(KillSwitch.isAvailable(persona: "ops-bot"), "Persona with an executable stop file is stoppable")
    if case .failure(let error) = KillSwitch.stop(persona: "ops-bot") { preconditionFailure("stop must succeed: \(error)") }
    let called = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    check(called == "argc=0", "stop command is run with no arguments")
    if case .success = KillSwitch.stop(persona: "missing") { preconditionFailure("missing stop command must fail") }
    let slowDir = dir.appendingPathComponent("slow-bot"), slow = slowDir.appendingPathComponent("stop")
    try FileManager.default.createDirectory(at: slowDir, withIntermediateDirectories: true)
    try Data("#!/bin/sh\nsleep 5\n".utf8).write(to: slow)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow.path)
    let started = Date()
    guard case .failure(let timeout) = KillSwitch.stop(persona: "slow-bot", timeout: 1) else { preconditionFailure("hung command must fail") }
    check(timeout.localizedDescription.contains("timed out") && Date().timeIntervalSince(started) < 4, "hung stop command is bounded by the timeout")
    let kill = try JSONDecoder().decode(MobileControl.self, from: Data(#"{"id":"11111111-1111-4111-8111-111111111111","sessionID":"s1","ticket":"g1","action":"kill","text":""}"#.utf8))
    check(kill.isValid && kill.successStatuses == ["stopped"], "kill with empty text is valid and acknowledges stopped")
    let killWithText = try JSONDecoder().decode(MobileControl.self, from: Data(#"{"id":"11111111-1111-4111-8111-111111111111","sessionID":"s1","ticket":"g1","action":"kill","text":"x"}"#.utf8))
    check(!killWithText.isValid, "kill with text is invalid")
    try FileManager.default.removeItem(at: dir)
}
