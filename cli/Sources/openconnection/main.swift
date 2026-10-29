import Clocks
import Foundation
import OpenConnectionCLI

// The composition root: one clock for the whole run.
let status = await CLI.run(Array(CommandLine.arguments.dropFirst()), env: .live(clock: SystemClock()))
exit(status)
