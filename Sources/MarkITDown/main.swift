import AppKit

let launch = Launch(arguments: Array(CommandLine.arguments.dropFirst()))
if case .invalid(let reason) = launch {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(2)
}

let app = NSApplication.shared
// `delegate` is weak on NSApplication, so this global is what keeps it alive.
let delegate = AppDelegate(launch: launch)
app.delegate = delegate
// A test run is an accessory and is never activated, so it cannot take the owner's keyboard.
if case .selfTest = launch {
    failIfEndedEarly()
    app.setActivationPolicy(.accessory)
} else {
    app.setActivationPolicy(.regular)
}
app.run()
