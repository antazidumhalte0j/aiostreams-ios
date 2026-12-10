import Darwin
import Foundation
import SwiftUI
import UIKit

/// What the app was doing when it last quit unexpectedly. A TV that isn't attached to a Mac keeps
/// no crash log anyone can read, so the app keeps its own: the stack when a signal ends it, and
/// what the Swift runtime printed (a failed check says why there), offered to the server's logs
/// at the next launch.
enum CrashReport {
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    private static let crashURL = folder.appendingPathComponent("last-crash.txt")
    private static let outputURL = folder.appendingPathComponent("output.txt")
    private static let previousOutputURL = folder.appendingPathComponent("output-previous.txt")

    /// The report of the last launch's crash, until it's sent or put aside.
    private(set) static var previous: String?

    /// Kept ready before any crash, as a signal handler may not allocate.
    fileprivate static var crashPath: UnsafeMutablePointer<CChar>?
    fileprivate static var frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 256)

    static func install() {
        let files = FileManager.default
        // The last launch's: a crash file is there only if it crashed.
        if let crash = try? String(contentsOf: crashURL, encoding: .utf8) {
            let output = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
            let tail = output.split(separator: "\n", omittingEmptySubsequences: false).suffix(80).joined(separator: "\n")
            previous = crash + "\n\nLast output:\n" + tail
            try? files.removeItem(at: crashURL)
        }
        try? files.removeItem(at: previousOutputURL)
        try? files.moveItem(at: outputURL, to: previousOutputURL)
        // What the Swift runtime and the app print goes to a file, as a TV shows it nowhere.
        if isatty(STDERR_FILENO) == 0 {
            let fd = open(outputURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            if fd >= 0 {
                dup2(fd, STDERR_FILENO)
                close(fd)
            }
        }
        crashPath = strdup(crashURL.path)
        // A stack of its own for the handler, so a stack that ran out can still be written down.
        let size = 64 * 1024
        var stack = stack_t(ss_sp: malloc(size), ss_size: size, ss_flags: 0)
        sigaltstack(&stack, nil)
        for signal in [SIGSEGV, SIGBUS, SIGTRAP, SIGILL, SIGABRT, SIGFPE] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = crashed
            action.sa_flags = SA_ONSTACK
            sigemptyset(&action.sa_mask)
            sigaction(signal, &action, nil)
        }
        NSSetUncaughtExceptionHandler { exception in
            let text = "Exception: \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.joined(separator: "\n") + "\n"
            FileHandle.standardError.write(Data(text.utf8))
        }
        if previous != nil { AppLog.warn("app", "the last launch quit unexpectedly") }
    }

    /// The report for the server's logs, with what the app was.
    static func text(_ crash: String) -> String {
        [
            "Crash report",
            "App: AIOStreams tvOS \(AppInfo.version)",
            "Device: \(AppInfo.deviceModel), tvOS \(UIDevice.current.systemVersion)",
            "",
            crash,
        ].joined(separator: "\n")
    }

    static func clear() { previous = nil }
}

/// Writes the signal and the stack to the crash file, then lets the signal end the app as it would have.
private func crashed(_ signal: Int32) {
    if let path = CrashReport.crashPath {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            var header = "Signal \(signal)\n"
            header.withUTF8 { _ = write(fd, $0.baseAddress, $0.count) }
            let count = backtrace(CrashReport.frames, 256)
            backtrace_symbols_fd(CrashReport.frames, count, fd)
            close(fd)
        }
    }
    Darwin.signal(signal, SIG_DFL)
    raise(signal)
}

/// At launch after a crash: offers the report to the server's logs.
struct CrashPrompt: ViewModifier {
    @EnvironmentObject private var session: Session
    @State private var asking = CrashReport.previous != nil

    func body(content: Content) -> some View {
        // Once signed in, where the report has a server to go to.
        content.alert(L("AIOStreams quit unexpectedly"),
                      isPresented: Binding(get: { asking && session.client != nil }, set: { asking = $0 })) {
            Button(L("Send report")) {
                guard let crash = CrashReport.previous, let client = session.client else { return }
                CrashReport.clear()
                Task {
                    do {
                        let answer = try await client.postText("/ClientLog/Document", CrashReport.text(crash))
                        AppLog.info("app", "crash report sent as \(answer["FileName"] as? String ?? "?")")
                    } catch {
                        AppLog.warn("app", "crash report not sent: \(error.localizedDescription)")
                    }
                }
            }
            Button(L("Not now"), role: .cancel) { CrashReport.clear() }
        } message: {
            Text(L("Send what it was doing to your server's logs, where it helps find the problem?"))
        }
    }
}
