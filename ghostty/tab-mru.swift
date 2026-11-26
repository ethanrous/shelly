// Switches Ghostty to the most recently used tab.
// Tab switches and the CMD+s marker title arrive as Accessibility notifications, so nothing polls.
// Build: swiftc -O -o ~/.local/bin/ghostty-tab-mru ghostty/tab-mru.swift

import AppKit
import ApplicationServices
import Carbon

let marker = "__ghostty_tab_mru__"
let bundleId = "com.mitchellh.ghostty"
let historyLength = 20

let script: NSAppleScript = {
	let source = """
		on currentTab()
			tell application id "\(bundleId)"
				set w to front window
				set t to selected tab of w
				return {id of w, id of t, name override of t}
			end tell
		end currentTab

		on tabIds()
			tell application id "\(bundleId)" to return id of tabs of front window
		end tabIds

		on selectTab(targetId)
			tell application id "\(bundleId)" to select tab (tab id targetId of front window)
		end selectTab

		on setOverride(tabId, value)
			tell application id "\(bundleId)" to set name override of (tab id tabId of front window) to value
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

// window id -> tab ids, most recent first
var history: [String: [String]] = [:]
// tab id -> name override seen when the tab was last focused
var overrides: [String: String] = [:]
// tab id -> the Accessibility window macOS uses for that tab
var tabWindows: [String: AXUIElement] = [:]
var currentWindow = ""
var currentTab = ""

func remember(_ windowId: String, _ tabId: String) {
	var tabs = history[windowId, default: []].filter { $0 != tabId }
	tabs.insert(tabId, at: 0)
	history[windowId] = Array(tabs.prefix(historyLength))
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
	var value: CFTypeRef?
	return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

// Raising a tab's window selects that tab. This is several times faster than the AppleScript
// `select tab` command, which stays as the fallback for tabs whose window is not known.
func select(_ target: String) -> Bool {
	if let window = tabWindows[target], AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success {
		return true
	}
	return call("selectTab", [target]) != nil
}

func switchBack() {
	let leaving = currentTab
	for target in history[currentWindow, default: []] where target != leaving {
		if select(target) {
			break
		}
		history[currentWindow]?.removeAll { $0 == target }
		tabWindows[target] = nil
	}
	call("setOverride", [leaving, overrides[leaving] ?? ""])
}

func refresh(_ window: AXUIElement?) {
	guard let result = call("currentTab"), result.numberOfItems == 3,
		let windowId = result.atIndex(1)?.stringValue,
		let tabId = result.atIndex(2)?.stringValue
	else { return }
	let override = result.atIndex(3)?.stringValue ?? ""
	currentWindow = windowId
	currentTab = tabId
	if let window {
		tabWindows[tabId] = window
	}
	if override == marker {
		switchBack()
		return
	}
	overrides[tabId] = override
	if history[windowId]?.first != tabId {
		remember(windowId, tabId)
	}
}

var observer: AXObserver?
var observedWindows: [AXUIElement] = []

func title(of element: AXUIElement) -> String? {
	attribute(element, kAXTitleAttribute) as? String
}

func watchTitle(of window: AXUIElement) {
	guard let observer, !observedWindows.contains(where: { CFEqual($0, window) }) else { return }
	if AXObserverAddNotification(observer, window, kAXTitleChangedNotification as CFString, nil) == .success {
		observedWindows.append(window)
	}
}

let onNotification: AXObserverCallback = { _, element, notification, _ in
	if (notification as String) == kAXTitleChangedNotification {
		if title(of: element) == marker {
			switchBack()
		}
		return
	}
	// A selected tab arrives as its own window; the app-level focus notification carries the app element.
	var window: AXUIElement?
	if (notification as String) == kAXMainWindowChangedNotification {
		window = element
	} else if let focused = attribute(element, kAXFocusedWindowAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() {
		window = (focused as! AXUIElement)
	}
	if let window {
		watchTitle(of: window)
	}
	refresh(window)
}

func attach(to app: NSRunningApplication) {
	detach()
	let pid = app.processIdentifier
	guard AXObserverCreate(pid, onNotification, &observer) == .success, let observer else { return }
	let element = AXUIElementCreateApplication(pid)
	AXObserverAddNotification(observer, element, kAXFocusedWindowChangedNotification as CFString, nil)
	AXObserverAddNotification(observer, element, kAXMainWindowChangedNotification as CFString, nil)
	CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
	onNotification(observer, element, kAXFocusedWindowChangedNotification as CFString, nil)
}

func detach() {
	if let observer {
		CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
	}
	observer = nil
	observedWindows = []
	history = [:]
	overrides = [:]
	tabWindows = [:]
}

let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
if !AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary) {
	FileHandle.standardError.write("Waiting for Accessibility permission\n".data(using: .utf8)!)
	while !AXIsProcessTrusted() {
		Thread.sleep(forTimeInterval: 2)
	}
}

let workspace = NSWorkspace.shared.notificationCenter
workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
	if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.bundleIdentifier == bundleId {
		attach(to: app)
	}
}
workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
	if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.bundleIdentifier == bundleId {
		detach()
	}
}
if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
	attach(to: app)
}

NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
