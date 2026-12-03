// Stands in for Treelab's private app on the engine's control socket (access addendum of 2026-12-01, lane acces-app):
// built into a .app bundle and signed `codesign -s - --identifier <id>` by scripts/treelab/app-access-check.sh, it runs
// its arguments as a child process that shares its standard input, output and error, waits for it and exits with its
// code. The child (the bundled CLI, or a bash standing in for lab) therefore has the stand-in app as its parent, as the
// CLI and lab have the real app.
// A stop signal (SIGINT, SIGTERM, SIGHUP) sent to the stand-in goes on to the child, and the stand-in keeps waiting: the
// child's own cleanup runs while its parent is still there. The child starts with these signals unblocked and handled
// by default, SIGINT even when the stand-in was started with it ignored (a background job of a script); a SIGTERM or
// SIGHUP its caller ignores (nohup, a job meant to outlive its terminal) stays ignored, here and in the child.
// Usage: launcher-app <program> [arguments...]   (PATH lookup; rc 127 when the program cannot start, 128+n when the
// child is killed by signal n, 2 on bad usage)
import Darwin

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("usage: launcher-app <program> [arguments...]\n", stderr)
    exit(2)
}

// SIGINT always; SIGTERM and SIGHUP unless the caller ignores them.
let stopSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP].filter { stop in
    var inherited = sigaction()
    sigaction(stop, nil, &inherited)
    let ignored = unsafeBitCast(inherited.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    return stop == SIGINT || !ignored
}
var child: pid_t = 0

// Blocked until the child exists: a signal that arrives meanwhile waits, then goes on to it.
var stops = sigset_t()
sigemptyset(&stops)
for stop in stopSignals { sigaddset(&stops, stop) }
var previousMask = sigset_t()
sigprocmask(SIG_BLOCK, &stops, &previousMask)
for stop in stopSignals {
    signal(stop) { received in
        if child > 0 { kill(child, received) }
    }
}

var attributes: posix_spawnattr_t?
posix_spawnattr_init(&attributes)
posix_spawnattr_setsigmask(&attributes, &previousMask)
posix_spawnattr_setsigdefault(&attributes, &stops)
posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

var childArguments: [UnsafeMutablePointer<CChar>?] = arguments.dropFirst().map { strdup($0) }
childArguments.append(nil)
var spawned: pid_t = 0
let spawnResult = posix_spawnp(&spawned, arguments[1], nil, &attributes, childArguments, environ)
posix_spawnattr_destroy(&attributes)
guard spawnResult == 0 else {
    fputs("launcher-app: cannot start \(arguments[1]): \(String(cString: strerror(spawnResult)))\n", stderr)
    exit(127)
}
child = spawned
sigprocmask(SIG_SETMASK, &previousMask, nil)

var status: Int32 = 0
while waitpid(child, &status, 0) == -1 {
    guard errno == EINTR else {
        fputs("launcher-app: waitpid failed: \(String(cString: strerror(errno)))\n", stderr)
        exit(127)
    }
}
let killedBy = status & 0x7f
exit(killedBy == 0 ? (status >> 8) & 0xff : 128 + killedBy)
