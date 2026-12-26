import AppKit
import QuickRingCore
import WebKit

let selfTest = CommandLine.arguments.contains("--self-test")
let application = NSApplication.shared
let applicationDelegate = Application(testing: selfTest)
application.setActivationPolicy(selfTest ? .prohibited : .accessory)
application.delegate = applicationDelegate
application.run()
