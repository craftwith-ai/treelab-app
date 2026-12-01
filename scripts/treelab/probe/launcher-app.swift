// Stands in for Treelab's private app on the engine's control socket (access addendum of 2026-12-01, lane acces-app):
// built into a .app bundle and signed `codesign -s - --identifier <id>` by scripts/treelab/app-access-check.sh, it runs
// its arguments as a child process that shares its standard input, output and error, waits for it and exits with its
// code. The child (the bundled CLI, or a bash standing in for lab) therefore has the stand-in app as its parent, as the
// CLI and lab have the real app.
// Usage: launcher-app <program> [arguments...]   (PATH lookup; rc 127 when the program cannot start, 128+n when the
// child is killed by signal n, 2 on bad usage)
import Darwin

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("usage: launcher-app <program> [arguments...]\n", stderr)
    exit(2)
}

var childArguments: [UnsafeMutablePointer<CChar>?] = arguments.dropFirst().map { strdup($0) }
childArguments.append(nil)
var child: pid_t = 0
let spawnResult = posix_spawnp(&child, arguments[1], nil, nil, childArguments, environ)
guard spawnResult == 0 else {
    fputs("launcher-app: cannot start \(arguments[1]): \(String(cString: strerror(spawnResult)))\n", stderr)
    exit(127)
}

var status: Int32 = 0
while waitpid(child, &status, 0) == -1 {
    guard errno == EINTR else {
        fputs("launcher-app: waitpid failed: \(String(cString: strerror(errno)))\n", stderr)
        exit(127)
    }
}
let signal = status & 0x7f
exit(signal == 0 ? (status >> 8) & 0xff : 128 + signal)
