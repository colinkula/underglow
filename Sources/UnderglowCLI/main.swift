// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UnderglowCore

let help = """
Use the keyboard lights through Underglow.

  underglow light --color blue [--effect breathe] [--for 30s]
  underglow progress 60 [--color green] [--for 60s]
  underglow keys W A S D [--color blue] [--rest white] [--for 30s]
  underglow alert [--color amber] [--for 5m]     something needs you; goes first
  underglow clear                                give the lights back
  underglow run -- <command>                     blue while it runs, then green or red
  underglow status [--json]
  underglow log [--around 3:04pm] [--last 2h] [--only lights]   what happened, from Underglow's log

Every light command takes --app <name> and --session <name>, so projects don't replace each other.
Colors: #RRGGBB or white, red, orange, amber, yellow, green, blue, purple, pink.
Effects: solid, breathe, spectrum, wave, off.
"""

func fail(_ message: String, code: Int32 = 64) -> Never {
    FileHandle.standardError.write(Data("underglow: \(message)\n".utf8))
    exit(code)
}

func seconds(_ text: String) -> Double? {
    let unit: Double = text.hasSuffix("d") ? 86400 : text.hasSuffix("h") ? 3600 : text.hasSuffix("m") ? 60 : 1
    return Double(text.last.map { "smhd".contains($0) } == true ? String(text.dropLast()) : text).map { $0 * unit }
}

@discardableResult
func put(_ request: LightRequest, app: String, session: String, timeout: Double = 1) -> (status: Int, body: Data)? {
    SocketClient.send("PUT", "/v1/lights/\(app)/\(session)", body: (try? JSONEncoder().encode(request)) ?? Data(), timeout: timeout)
}

func finish(_ reply: (status: Int, body: Data)?) -> Never {
    guard let reply else { fail("Underglow isn't running.", code: 69) }
    guard reply.status < 300 else {
        fail((try? JSONDecoder().decode([String: String].self, from: reply.body))?["error"] ?? "Something went wrong.", code: 65)
    }
    exit(0)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let verb = arguments.first else { print(help); exit(0) }
arguments.removeFirst()

// Claude Code's hooks run this. It must never slow Claude down, print anything or fail.
if verb == "claude" {
    guard let event = try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any],
          let session = event["session_id"] as? String, Leases.isValidName(session) else { exit(0) }
    switch ClaudeCode.action(for: event) {
    case .show(let request): put(request, app: ClaudeCode.app, session: session, timeout: 0.3)
    case .clear: _ = SocketClient.send("DELETE", "/v1/lights/\(ClaudeCode.app)/\(session)", timeout: 0.3)
    case .ignore: break
    }
    exit(0)
}

var request = LightRequest()
var rest: String?
var around: String?, last: Double?, only: String?
var app = "command", session = "main", json = false, plain: [String] = [], child: [String] = []
while !arguments.isEmpty {
    let word = arguments.removeFirst()
    func value() -> String {
        guard !arguments.isEmpty else { fail("\(word) needs a value.") }
        return arguments.removeFirst()
    }
    switch word {
    case "--": child = arguments; arguments = []
    case "--app": app = value()
    case "--session": session = value()
    case "--color": request.color = value()
    case "--rest": rest = value()
    case "--effect":
        let name = value()
        guard let effect = Effect(rawValue: name) else { fail("There's no effect called \(name).") }
        request.effect = effect
    case "--for":
        let text = value()
        guard let length = seconds(text) else { fail("--for needs a time, like 30s or 5m.") }
        request.seconds = length
    case "--json": json = true
    case "--around": around = value()
    case "--only": only = value()
    case "--last":
        guard let length = seconds(value()) else { fail("--last needs a time, like 30m or 2h.") }
        last = length
    default:
        guard !word.hasPrefix("--") else { fail("There's no option called \(word). Try: underglow help") }
        plain.append(word)
    }
}
guard Leases.isValidName(app), Leases.isValidName(session) else { fail("Names use letters, numbers, dots, dashes and underscores.") }

switch verb {
case "light":
    finish(put(request, app: app, session: session))
case "progress":
    guard let percent = plain.first.flatMap({ Int($0) }) else { fail("Say how far along it is: underglow progress 60") }
    request.progress = percent
    request.color = request.color ?? "blue"
    request.seconds = request.seconds ?? 60
    finish(put(request, app: app, session: session))
case "keys":
    guard !plain.isEmpty else { fail("Say which keys: underglow keys W A S D") }
    let color = request.color ?? "blue"
    request.keys = Dictionary(plain.map { ($0.lowercased(), color) }, uniquingKeysWith: { $1 })
    request.color = rest
    finish(put(request, app: app, session: session))
case "alert":
    request.alert = true
    request.color = request.color ?? "amber"
    request.effect = request.effect ?? .breathe
    request.seconds = request.seconds ?? 300
    finish(put(request, app: app, session: session))
case "clear":
    finish(SocketClient.send("DELETE", "/v1/lights/\(app)/\(session)"))
case "status":
    guard let reply = SocketClient.send("GET", "/v1/status") else { fail("Underglow isn't running.", code: 69) }
    if json { print(String(decoding: reply.body, as: UTF8.self)); exit(0) }
    guard let status = try? JSONDecoder().decode(Status.self, from: reply.body) else { fail("Something went wrong.", code: 65) }
    func line(_ name: String, _ device: Status.Device) {
        print("\(name): \(device.battery.map { "\($0)%\(device.charging == true ? ", charging" : "")" } ?? "no battery reading") (\(device.connection))")
    }
    line("Keyboard", status.keyboard)
    line("Mouse", status.mouse)
    print("Lights: \(status.lights)")
case "log":
    // Reads the files, so it works when Underglow isn't running and the API never has to share them.
    let area = only.flatMap(Journal.Area.init(rawValue:))
    guard only == nil || area != nil else { fail("--only takes one of: \(Journal.Area.allCases.map(\.rawValue).joined(separator: ", ")).") }
    var from = Date().addingTimeInterval(-(last ?? 3600)), to = Date()
    if let around {
        guard let moment = Journal.moment(around) else { fail("--around needs a time, like 3:04pm or \"2026-12-29 15:04\".") }
        (from, to) = (moment.addingTimeInterval(-(last ?? 600)), moment.addingTimeInterval(last ?? 600))
    }
    let lines = Journal.lines(from: from, to: to, area: area)
    print(lines.isEmpty ? "Nothing was logged then." : lines.joined(separator: "\n"))
case "run":
    guard !child.isEmpty else { fail("Say what to run: underglow run -- npm test") }
    if session == "main" { session = "run-\(getpid())" }
    // Control-C goes to the command. This stays around long enough to report how it ended.
    signal(SIGINT, SIG_IGN)
    signal(SIGQUIT, SIG_IGN)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    var defaults = sigset_t()
    sigemptyset(&defaults); sigaddset(&defaults, SIGINT); sigaddset(&defaults, SIGQUIT)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
    var pid: pid_t = 0
    let arguments = child.map { strdup($0) } + [nil]
    let result = posix_spawnp(&pid, child[0], nil, &attributes, arguments, environ)
    guard result == 0 else { fail("Couldn't run \(child[0]): \(String(cString: strerror(result)))", code: 127) }
    let (runApp, runSession) = (app, session)
    Thread.detachNewThread {
        while true { put(LightRequest(color: "blue", effect: .breathe, seconds: 120), app: runApp, session: runSession); sleep(60) }
    }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    let signalled = status & 0x7F
    let code = signalled != 0 ? 128 + signalled : (status >> 8) & 0xFF
    put(LightRequest(color: code == 0 ? "green" : "red", effect: .solid, seconds: 5), app: app, session: session)
    exit(code)
case "help", "--help", "-h":
    print(help)
default:
    fail("There's no command called \(verb). Try: underglow help")
}
