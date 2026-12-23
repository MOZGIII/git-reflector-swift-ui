import Foundation
import ReflectorMock

// A stand-in for a reflector, for working on the app with none:
//
//     swift run --package-path ReflectorKit mock-reflector [--still] [SOCKET]
//
// It serves the control API on SOCKET, /tmp/git-reflector-mock.sock unless given, and makes
// things happen: transfers that start, progress and end, a prompt every so often, and an
// unknown key. With --still it has one of each and nothing happens until the app asks.

var arguments = Array(CommandLine.arguments.dropFirst())
let still = arguments.contains("--still")
arguments.removeAll { $0 == "--still" }
let home = FileManager.default.homeDirectoryForCurrentUser.path
let state = still ? MockReflector.scene() : MockReflector.state(configFile: home + "/.git-reflector/config.toml")
let reflector = MockReflector(socketPath: arguments.first ?? "/tmp/git-reflector-mock.sock", state: state)
reflector.logs { print($0) }
setvbuf(stdout, nil, _IOLBF, 0)

do {
    try reflector.start()
} catch {
    FileHandle.standardError.write(Data("mock-reflector: \(error)\n".utf8))
    exit(1)
}
if !still { reflector.simulate() }

// The socket goes with the mock, as the reflector's does.
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
let signals = [SIGINT, SIGTERM].map { number in
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        reflector.stop()
        exit(0)
    }
    source.resume()
    return source
}
dispatchMain()
