import CryptoKit
import Foundation
import Observation

/// Runs the Obscura engine in the background to turn a web page into text for the
/// assistant. Each read is a new process with no cookies, in a sandbox that can't
/// see the user's files, and everything it writes is deleted afterwards.
@MainActor
@Observable
final class NightVisionReader {
    static let shared = NightVisionReader()

    enum State: Equatable {
        case missing
        case downloading
        case ready
        case failed(String)
    }

    private(set) var state: State

    private nonisolated static let version = "v0.2.9"
    // From the release's SHA256SUMS, and the `obscura` file inside each archive.
    #if arch(arm64)
    private nonisolated static let archive = "obscura-aarch64-macos-no-render.tar.gz"
    private nonisolated static let archiveHash = "b3de912fbe7a890cf1e148d19f3e97133a6fe2f2df7f54e9619d9a92f482777f"
    private nonisolated static let binaryHash = "f38b86b84c97e679f20ef814eeb26198bfbd6451fe7a7fcadf4c3049395b012f"
    #else
    private nonisolated static let archive = "obscura-x86_64-macos-no-render.tar.gz"
    private nonisolated static let archiveHash = "5bd8b067e2fabd0989496b91c543f74a1ec00e44499e29018553b0152a69ec11"
    private nonisolated static let binaryHash = "71c33661e5b5293e4136121a0fe7095394180ca82ec11d140137ffb7bb2e05b2"
    #endif

    private nonisolated static var binary: URL {
        URL.applicationSupportDirectory.appending(path: "Ren/AIReader/\(version)/obscura")
    }

    private init() {
        state = FileManager.default.isExecutableFile(atPath: Self.binary.path) ? .ready : .missing
    }

    func install() async {
        guard state != .downloading, state != .ready else { return }
        state = .downloading
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.proxyConfigurations = try NightVisionProxySettings.shared.configurations()
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            let source = URL(string: "https://github.com/h4ckf0r0day/obscura/releases/download/\(Self.version)/\(Self.archive)")!
            let (file, response) = try await session.download(from: source)
            defer { try? FileManager.default.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw NightVisionError.helper("The reader couldn’t be downloaded.")
            }
            try await Task.detached { try Self.unpack(file) }.value
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private nonisolated static func hash(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func unpack(_ file: URL) throws {
        guard try hash(of: file) == archiveHash else {
            throw NightVisionError.helper("The downloaded reader didn’t match its published checksum, so it was discarded.")
        }
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appending(path: "ren-reader-\(UUID().uuidString)")
        try files.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: scratch) }
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-xzf", file.path, "-C", scratch.path, "obscura"]
        try tar.run()
        tar.waitUntilExit()
        let unpacked = scratch.appending(path: "obscura")
        guard tar.terminationStatus == 0, try hash(of: unpacked) == binaryHash else {
            throw NightVisionError.helper("The reader couldn’t be unpacked.")
        }
        try files.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.removeItem(at: binary)
        try files.moveItem(at: unpacked, to: binary)
    }

    /// The text of `url` as a signed-out visitor sees it.
    func read(_ url: URL) async throws -> String {
        guard state == .ready else { throw NightVisionError.helper("Download the link reader first.") }
        guard let url = BrowserLibrary.webURL(url.absoluteString) else {
            throw NightVisionError.helper("Only web addresses can be read.")
        }
        // Also checks that a proxy, when set, is usable.
        _ = try NightVisionProxySettings.shared.configurations()
        let settings = NightVisionProxySettings.shared
        let run = ReaderRun()
        do {
            return try await withTaskCancellationHandler {
                try await run.start(binary: Self.binary, binaryHash: Self.binaryHash, url: url,
                                    proxy: settings.active, password: settings.password)
            } onCancel: {
                run.kill()
            }
        } catch ReaderRun.Failure.changedBinary {
            state = .missing
            throw NightVisionError.helper("The link reader was changed on disk. Download it again.")
        }
    }

    /// This build of the engine has no layout, so its `innerText` includes scripts, styles
    /// and menus. This keeps the main content, with a line for each block.
    private nonisolated static let extractText = #"""
        (() => {
            const skip = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SVG', 'NAV', 'FOOTER', 'IFRAME', 'BUTTON', 'SELECT', 'TEXTAREA']);
            const block = /^(ADDRESS|ARTICLE|ASIDE|BLOCKQUOTE|BR|DD|DIV|DL|DT|FIGCAPTION|FIGURE|H[1-6]|HEADER|HR|LI|MAIN|OL|P|PRE|SECTION|TABLE|TR|UL)$/;
            const read = root => {
                let out = '';
                const walk = node => {
                    if (out.length > 600000) return;
                    if (node.nodeType === 3) { out += node.nodeValue.replace(/\s+/g, ' '); return; }
                    if (node.nodeType !== 1) return;
                    const tag = node.tagName.toUpperCase();
                    if (skip.has(tag) || node.hasAttribute('hidden') || node.getAttribute('aria-hidden') === 'true') return;
                    const breaks = block.test(tag);
                    if (breaks) out += '\n'; else if (tag === 'TD' || tag === 'TH') out += ' ';
                    for (const child of node.childNodes) walk(child);
                    if (breaks) out += '\n';
                };
                walk(root);
                return out.replace(/ *\n\s*/g, '\n').replace(/ {2,}/g, ' ').trim();
            };
            const main = document.querySelector('main, [role=main], article');
            const text = main ? read(main) : '';
            return text.length > 500 || !document.body ? text : read(document.body);
        })()
        """#

    nonisolated static func sandboxProfile(url: URL, proxy: NightVisionProxy?) -> String {
        let resolver = #"(literal "/private/var/run/mDNSResponder")"#
        let network: String
        if let proxy {
            // Only the proxy can be reached. Without access to DNS, a lookup can't leak either.
            if proxy.isLocal {
                network = #"(remote ip "localhost:\#(proxy.port)")"#
            } else {
                network = #"(remote tcp "*:\#(proxy.port)")"# + (proxy.isIPAddress ? "" : " " + resolver)
            }
        } else {
            let ports = Set([80, 443, url.port ?? 443]).sorted()
            network = ports.map { #"(remote tcp "*:\#($0)")"# }.joined(separator: " ") + " " + resolver
        }
        return """
            (version 1)
            (deny default)
            (import "system.sb")
            (allow process-exec (literal (param "BIN")))
            (allow sysctl-read)
            (allow mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.trustd.agent")
                (global-name "com.apple.SystemConfiguration.configd"))
            (allow file-read* (literal (param "BIN")) (subpath "/System") (subpath "/usr/lib")
                (subpath "/Library/Keychains") (literal "/private/etc/ssl/cert.pem")
                (literal "/private/etc/resolv.conf") (literal "/private/etc/hosts")
                (literal "/private/var/run/resolv.conf"))
            (allow file-read* file-write* (subpath (param "WORK")))
            (allow system-socket)
            (allow network-outbound \(network))
            """
    }

    fileprivate nonisolated static func proxyArgument(_ proxy: NightVisionProxy, password: String) -> String {
        // socks5h sends site names to the proxy; plain socks5 would look them up here.
        var text = proxy.kind == .socks5 ? "socks5h://" : "http://"
        if !proxy.username.isEmpty {
            let escape = { (part: String) in part.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
            text += "\(escape(proxy.username)):\(escape(password))@"
        }
        return text + (proxy.host.contains(":") ? "[\(proxy.host)]" : proxy.host) + ":\(proxy.port)"
    }

    /// One engine process. `kill` may be called from any thread.
    private final class ReaderRun: @unchecked Sendable {
        enum Failure: Error { case changedBinary }

        private static let outputLimit = 2_000_000
        private let lock = NSLock()
        private var process: Process?
        private var stopped = false

        func kill() {
            lock.withLock {
                stopped = true
                if let process, process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }

        func start(binary: URL, binaryHash: String, url: URL, proxy: NightVisionProxy?, password: String) async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try self.run(binary: binary, binaryHash: binaryHash, url: url, proxy: proxy, password: password)
                    })
                }
            }
        }

        /// The sandbox compares real paths, and the temporary folder is behind a link.
        private static func realPath(_ url: URL) throws -> String {
            guard let real = realpath(url.path, nil) else { throw NightVisionError.helper("The reader couldn’t start.") }
            defer { free(real) }
            return String(cString: real)
        }

        private func run(binary: URL, binaryHash: String, url: URL, proxy: NightVisionProxy?, password: String) throws -> String {
            guard try NightVisionReader.hash(of: binary) == binaryHash else { throw Failure.changedBinary }
            let files = FileManager.default
            let created = files.temporaryDirectory.appending(path: "ren-reader-\(UUID().uuidString)")
            try files.createDirectory(at: created, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: created) }
            let work = try Self.realPath(created), engine = try Self.realPath(binary)

            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
            process.arguments = [
                "-D", "BIN=\(engine)", "-D", "WORK=\(work)",
                "-p", NightVisionReader.sandboxProfile(url: url, proxy: proxy),
                engine, "fetch", url.absoluteString, "--eval", NightVisionReader.extractText, "--quiet", "--timeout", "20",
            ] + (proxy.map { ["--proxy", NightVisionReader.proxyArgument($0, password: password)] } ?? [])
            process.environment = ["HOME": work, "TMPDIR": work, "PATH": "/usr/bin:/bin"]
            process.currentDirectoryURL = URL(filePath: work)
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try lock.withLock {
                if stopped { throw CancellationError() }
                try process.run()
                self.process = process
            }
            let timeout = DispatchWorkItem { [weak self] in self?.kill() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: timeout)
            defer { timeout.cancel() }

            var data = Data()
            while data.count < Self.outputLimit,
                  let chunk = try output.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
                data.append(chunk)
            }
            let full = data.count >= Self.outputLimit
            if full { kill() }
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard full || process.terminationStatus == 0, !text.isEmpty else {
                throw NightVisionError.helper("The page couldn’t be read.")
            }
            return text
        }
    }
}
