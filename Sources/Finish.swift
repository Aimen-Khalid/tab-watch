import Foundation

/// Commits what is left in a worktree, pushes its branch, and only then puts the worktree in the Trash. Every step must have worked
/// before the next one starts, and it always does the same thing with the same message.
enum Finish {
    static let message = "Save work before removing worktree"

    /// What would happen, for the person to read first.
    struct Plan: Equatable { let files: [String]; let state: String; let branch: String; let remote: String; let host: String }
    enum Answer { case ready(Plan), stop(String) }
    enum Outcome: Equatable { case done, stopped(String) }

    static let secrets = [".env", ".pem", ".p12", ".pfx", ".key", ".keystore", ".jks", "id_rsa", "id_ed25519", "id_ecdsa", ".npmrc", ".netrc", "credentials.json", "service-account.json", "secrets.json", "secrets.yml", "secrets.yaml"]
    static func looksSecret(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased()
        if [".example", ".sample", ".template", ".pub"].contains(where: n.hasSuffix) { return false }
        return n.hasPrefix(".env") || secrets.contains { n == $0 || ($0.hasPrefix(".") && n.hasSuffix($0)) }
    }

    /// Runs git with the person's own settings, so the commit is theirs and their hooks and sign-in are used. It never asks for anything.
    static func git(_ root: String, _ args: [String], limit: Double = 60) -> (ok: Bool, text: String) {
        guard let program = GitPlaces.program else { return (false, "git was not found on this Mac") }
        let p = Process(), out = Pipe(), home = NSHomeDirectory()
        p.executableURL = URL(fileURLWithPath: program); p.arguments = ["-c", "core.fsmonitor=false", "-C", root] + args
        var env = ["HOME": home, "USER": NSUserName(), "PATH": "/usr/local/bin:/opt/homebrew/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -oBatchMode=yes", "GIT_EDITOR": "true"]
        env["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]; env["TMPDIR"] = NSTemporaryDirectory()
        p.environment = env; p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (false, "git could not be started") }
        let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit, execute: stop)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit(); let late = p.terminationReason == .uncaughtSignal; stop.cancel()
        return (p.terminationStatus == 0 && !late, late ? "It took too long" : text)
    }
    private static func line(_ root: String, _ args: [String]) -> String? { let r = git(root, args); let t = r.text.trimmingCharacters(in: .whitespacesAndNewlines); return r.ok && !t.isEmpty ? t : nil }
    /// The part of git's answer that says why.
    private static func why(_ s: String) -> String {
        let l = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return String((l.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") || $0.hasPrefix("! ") || $0.contains("[rejected]") || $0.contains("Please tell me who you are") } ?? l.last ?? "no reason given").prefix(220))
    }

    static func plan(_ t: Tree) -> Answer {
        let r = t.id
        if t.blocked { return .stop(t.caution ?? "It is in use") }
        guard let branch = line(r, ["symbolic-ref", "-q", "--short", "HEAD"]) else { return .stop("No branch is checked out, so there is nothing to push to") }
        if branch == t.place.work?.main || branch == "main" || branch == "master" { return .stop("It is on \(branch). Push that one yourself") }
        guard let store = line(r, ["rev-parse", "--absolute-git-dir"]) else { return .stop("git could not read it") }
        if ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "BISECT_LOG"].contains(where: { FileManager.default.fileExists(atPath: store + "/" + $0) }) { return .stop("A merge or rebase is not finished in it") }
        let remotes = (line(r, ["remote"]) ?? "").split(separator: "\n").map(String.init), own = line(r, ["config", "branch.\(branch).pushRemote"]) ?? line(r, ["config", "branch.\(branch).remote"])
        guard let remote = [own, "origin"].compactMap({ $0 }).first(where: remotes.contains) ?? (remotes.count == 1 ? remotes[0] : nil) else { return .stop("The project has no remote to push to") }
        // Never show a password that is part of the address.
        let url = line(r, ["remote", "get-url", "--push", remote]) ?? remote, host = url.replacingOccurrences(of: #"^[a-z+]+://([^/@]*@)?|^[^/@:]+@"#, with: "", options: .regularExpression).replacingOccurrences(of: ".git", with: "", options: [.anchored, .backwards])
        // Names between zero bytes, so spaces and other letters come through as they are.
        let s = git(r, ["status", "--porcelain", "-z", "--untracked-files=all", "--no-renames"])
        guard s.ok else { return .stop("git could not count the changes") }
        let rows = s.text.split(separator: "\0").map(String.init).filter { $0.count > 3 }, files = rows.map { String($0.dropFirst(3)) }
        if rows.contains(where: { ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(String($0.prefix(2))) }) { return .stop("It has conflicts that are not solved") }
        if let f = zip(rows, files).first(where: { !$0.0.hasPrefix("D") && !$0.0.hasPrefix(" D") && looksSecret($0.1) })?.1 { return .stop("\(f) may hold a password or key. Commit or ignore it yourself first") }
        return .ready(Plan(files: files, state: rows.joined(separator: "\n") + "|" + (line(r, ["rev-parse", "HEAD"]) ?? ""), branch: branch, remote: remote, host: host))
    }

    static func run(_ t: Tree, _ shown: Plan, finder: TreeFinder) -> Outcome {
        let r = t.id; var now = t; now.programs = TreeFinder.programs(in: [r])[r] ?? []
        switch plan(now) { case .stop(let w): return .stopped(w); case .ready(let p): if p != shown { return .stopped("Its files changed since you looked. Nothing was done") } }
        if !shown.files.isEmpty {
            let a = git(r, ["add", "--all"]); guard a.ok else { return .stopped("Adding the files did not work. \(why(a.text))") }
            let c = git(r, ["commit", "-m", message], limit: 300)
            guard c.ok else { _ = git(r, ["reset", "-q"]); return .stopped("The commit did not work, so nothing was pushed or deleted. \(why(c.text))") }
        }
        let p = git(r, ["push", "--set-upstream", shown.remote, "HEAD:refs/heads/\(shown.branch)"], limit: 900)
        guard p.ok else { return .stopped("The push did not work, so nothing was deleted.\(shown.files.isEmpty ? "" : " Your changes are committed in the worktree.") \(why(p.text))") }
        // Ask the server itself, not git's own idea of it.
        guard let head = line(r, ["rev-parse", "HEAD"]), let there = line(r, ["ls-remote", shown.remote, "refs/heads/\(shown.branch)"]), there.hasPrefix(head) else { return .stopped("The branch on \(shown.host) could not be checked, so nothing was deleted") }
        switch finder.delete(t, evenWithChanges: false, evenIfUsed: true) { case .deleted: return .done; case .skipped(let w): return .stopped("It is committed and pushed, but was not deleted. \(w)") }
    }
}
