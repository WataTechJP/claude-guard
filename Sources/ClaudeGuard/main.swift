import AppKit

// main.swift は常にメインスレッドで実行されるため
// MainActor.assumeIsolated で AppDelegate を安全に生成する
let app = NSApplication.shared
var appDelegate: AppDelegate!
MainActor.assumeIsolated {
    appDelegate = AppDelegate()
    app.delegate = appDelegate
}
app.run()
