// Titles each Ghostty tab "<glyph> <directory>" using the tab's name override.
// The glyph is the leading symbol of the program's own title (the Claude Code spinner, π for pi),
// or a fixed symbol for other foreground programs. A shell at its prompt gets no glyph.
// Overrides this helper did not write, such as a title set with prompt_tab_title, are left alone.
// Build: swiftc -O -o ~/.local/bin/ghostty-tab-title ghostty/tab-title.swift

import AppKit
import Carbon
import Darwin

let bundleId = "com.mitchellh.ghostty"
let tabMruMarker = "__ghostty_tab_mru__"
let pollInterval = 0.4
let shells: Set<String> = ["zsh", "bash", "fish", "sh", "login"]
let programGlyphs = ["nvim": "✎", "vim": "✎"]
let defaultGlyph = "▶"

let script: NSAppleScript = {
	let source = """
		on snapshot()
			tell application id "\(bundleId)"
				set out to {}
				repeat with w in windows
					repeat with t in tabs of w
						set f to focused terminal of t
						set o to ""
						set n to ""
						set d to ""
						set p to 0
						try
							set o to name override of t
						end try
						try
							set n to name of f
						end try
						try
							set d to working directory of f
						end try
						try
							set p to pid of f
						end try
						set end of out to {id of t, o, n, d, p}
					end repeat
				end repeat
				return out
			end tell
		end snapshot

		on setOverride(tabId, value)
			tell application id "\(bundleId)"
				repeat with w in windows
					try
						set name override of (tab id tabId of w) to value
						return
					end try
				end repeat
			end tell
		end setOverride
		"""
	let s = NSAppleScript(source: source)!
	var error: NSDictionary?
	if !s.compileAndReturnError(&error) {
		fatalError("AppleScript compile failed: \(String(describing: error))")
	}
	return s
}()

@discardableResult
func call(_ handler: String, _ args: [String] = []) -> NSAppleEventDescriptor? {
	let params = NSAppleEventDescriptor.list()
	for (i, arg) in args.enumerated() {
		params.insert(NSAppleEventDescriptor(string: arg), at: i + 1)
	}
	let event = NSAppleEventDescriptor.appleEvent(
		withEventClass: AEEventClass(kASAppleScriptSuite),
		eventID: AEEventID(kASSubroutineEvent),
		targetDescriptor: NSAppleEventDescriptor(processIdentifier: getpid()),
		returnID: AEReturnID(kAutoGenerateReturnID),
		transactionID: AETransactionID(kAnyTransactionID))
	event.setDescriptor(NSAppleEventDescriptor(string: handler.lowercased()), forKeyword: AEKeyword(keyASSubroutineName))
	event.setDescriptor(params, forKeyword: keyDirectObject)
	var error: NSDictionary?
	let result = script.executeAppleEvent(event, error: &error)
	if let error {
		FileHandle.standardError.write("\(handler) failed: \(error)\n".data(using: .utf8)!)
	}
	return result
}

struct Tab {
	let id: String
	let override: String
	let title: String
	let directory: String
	let pid: Int32
}

func snapshot() -> [Tab]? {
	guard let list = call("snapshot") else { return nil }
	var tabs: [Tab] = []
	for i in stride(from: 1, through: list.numberOfItems, by: 1) {
		guard let item = list.atIndex(i), item.numberOfItems == 5, let id = item.atIndex(1)?.stringValue else { continue }
		tabs.append(Tab(
			id: id,
			override: item.atIndex(2)?.stringValue ?? "",
			title: item.atIndex(3)?.stringValue ?? "",
			directory: item.atIndex(4)?.stringValue ?? "",
			pid: item.atIndex(5)?.int32Value ?? 0))
	}
	return tabs
}

func processName(_ pid: Int32) -> String {
	guard pid > 0 else { return "" }
	var buffer = [CChar](repeating: 0, count: 256)
	guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
	return String(cString: buffer)
}

let home = FileManager.default.homeDirectoryForCurrentUser.path

func directoryLabel(_ path: String) -> String {
	let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
	if trimmed.isEmpty { return "" }
	if trimmed == home { return "~" }
	if trimmed == "/" { return "/" }
	return (trimmed as NSString).lastPathComponent
}

// A program title that starts with one non-ASCII character and a space, such as "✳ Claude Code" or "π - repo".
func titleGlyph(_ title: String) -> String? {
	guard let first = title.first, !first.isASCII, title.dropFirst().first == " " else { return nil }
	return String(first)
}

func label(for tab: Tab) -> String {
	let directory = directoryLabel(tab.directory)
	if directory.isEmpty { return tab.title }
	let name = processName(tab.pid)
	let glyph = titleGlyph(tab.title) ?? (shells.contains(name) ? nil : programGlyphs[name] ?? defaultGlyph)
	guard let glyph else { return directory }
	return "\(glyph) \(directory)"
}

// tab id -> every override value this helper has written to that tab
var written: [String: Set<String>] = [:]

// Matches overrides from an earlier run of this helper that Ghostty restored with the window state.
func looksGenerated(_ override: String, _ tab: Tab) -> Bool {
	let directory = directoryLabel(tab.directory)
	if override == directory { return true }
	return override.dropFirst().first == " " && String(override.dropFirst(2)) == directory
}

func isOurs(_ tab: Tab) -> Bool {
	tab.override.isEmpty || written[tab.id]?.contains(tab.override) == true || looksGenerated(tab.override, tab)
}

func update() {
	guard let tabs = snapshot() else { return }
	let live = Set(tabs.map(\.id))
	written = written.filter { live.contains($0.key) }
	for tab in tabs {
		if tab.override == tabMruMarker || !isOurs(tab) { continue }
		let wanted = label(for: tab)
		if wanted == tab.override { continue }
		if call("setOverride", [tab.id, wanted]) != nil {
			written[tab.id, default: []].insert(wanted)
		}
	}
}

func clearOverrides() {
	guard let tabs = snapshot() else { return }
	for tab in tabs where !tab.override.isEmpty && tab.override != tabMruMarker && isOurs(tab) {
		call("setOverride", [tab.id, ""])
	}
}

var timer: Timer?

func start() {
	guard timer == nil else { return }
	update()
	timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { _ in update() }
}

func stop() {
	timer?.invalidate()
	timer = nil
	written = [:]
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
	signal(sig, SIG_IGN)
	let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
	source.setEventHandler {
		if let running = timer {
			running.invalidate()
			clearOverrides()
		}
		exit(0)
	}
	source.resume()
	signalSources.append(source)
}

let workspace = NSWorkspace.shared.notificationCenter
workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
	if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.bundleIdentifier == bundleId {
		start()
	}
}
workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
	if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.bundleIdentifier == bundleId {
		stop()
	}
}
if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty {
	start()
}

NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
