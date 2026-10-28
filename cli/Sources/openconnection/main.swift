import Foundation
import OpenConnectionCLI

let status = await CLI.run(Array(CommandLine.arguments.dropFirst()), env: .live())
exit(status)
