import Foundation

/// Small, bounded signals extracted in the hook process. No shell execution,
/// repository mutations, upload or retention of source, diff or transcript text.
public enum ProjectSignals {
    static func clean(_ text: String) -> String? {
        let v = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !v.isEmpty, v.utf8.count < 4096, !v.contains("://"), !v.hasPrefix("//"),
              v.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
        return v
    }

    public static func localFile(_ path: String, cwd: String?) -> String? {
        guard let v = clean(path) else { return nil }
        let url: URL
        if v.hasPrefix("/") { url = URL(fileURLWithPath:v) }
        else if v.hasPrefix("~/") { url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(v.dropFirst(2))) }
        else if let cwd, cwd.hasPrefix("/") { url = URL(fileURLWithPath:cwd).appendingPathComponent(v) }
        else { return nil }
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Repo root or explicitly supplied workspace. Resolve each worktree's own
    /// HEAD. Do not use the common Git directory as the project identifier.
    public static func project(_ cwd: String) -> (folder:String,branch:String?)? {
        guard cwd.hasPrefix("/"), let path = localFile(cwd,cwd:nil) else { return nil }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath:path,isDirectory:&isDir),isDir.boolValue else { return nil }
        let stop = ["/",fm.homeDirectoryForCurrentUser.path,"/Users","/tmp","/private/tmp","/var","/private/var","/Volumes"]
        guard !stop.contains(path) else { return nil }
        func read(_ url:URL) -> String? {
            guard (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
                  let h = try? FileHandle(forReadingFrom:url) else { return nil }
            defer { try? h.close() }
            guard let d = try? h.read(upToCount:2048) else { return nil }
            return String(decoding:d,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        var dir = URL(fileURLWithPath:path)
        for _ in 0..<18 {
            if stop.contains(dir.path) { break }
            var git = dir.appendingPathComponent(".git")
            if fm.fileExists(atPath:git.path,isDirectory:&isDir) {
                if !isDir.boolValue, let pointer = read(git), pointer.hasPrefix("gitdir: "),
                   let target = localFile(String(pointer.dropFirst(8)),cwd:dir.path) {
                    git = URL(fileURLWithPath:target)
                }
                let head = read(git.appendingPathComponent("HEAD")) ?? ""
                let branch = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst(16).prefix(96)) : nil
                return (dir.path,branch)
            }
            dir.deleteLastPathComponent()
        }
        return (path,nil)
    }

    /// Exact write tools only. Never infer a write from a command, prose or a read.
    public static func writePaths(_ tool: String, _ input: [String:Any]) -> [String] {
        switch tool.lowercased() {
        case "edit","write","multiedit","notebookedit","write_file","write_to_file","edit_file",
             "replace_file_content","multi_replace_file_content","patch_file":
            for key in ["file_path","filePath","path","notebook_path","TargetFile","target_file","targetFile","AbsolutePath"] {
                if let raw = input[key] as? String, let path = clean(raw) { return [path] }
            }
        case "apply_patch":
            guard let patch = (input["patch"] ?? input["input"]) as? String, patch.hasPrefix("*** Begin Patch") else { return [] }
            let markers = ["*** Update File: ","*** Add File: ","*** Move to: "]
            var paths = [String]()
            for line in patch.prefix(524288).split(whereSeparator:\.isNewline) {
                if let prefix = markers.first(where: { line.hasPrefix($0) }), let value = clean(String(line.dropFirst(prefix.count))) {
                    paths.append(value)
                    if paths.count >= 24 { break }
                }
            }
            return paths
        default: break
        }
        return []
    }

    public static func signature(_ path: String) -> String? {
        var info = stat()
        guard stat(path,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    /// Only an explicit final local link or a verified write into an output
    /// directory qualifies. Finder access revalidates every path on demand.
    public static func deliverables(text: String, paths: [String], cwd: String?) -> [String] {
        var result = [String]()
        func append(_ raw: String, explicit: Bool) {
            guard result.count < 12 else { return }
            var raw = raw
            if raw.hasPrefix("file://") {
                guard let url = URL(string:raw),url.isFileURL,(url.host ?? "").isEmpty else { return }
                raw = url.path
            }
            guard let path = localFile(raw,cwd:cwd), !result.contains(path), isDeliverable(path,explicit:explicit) else { return }
            result.append(path)
        }
        let content = String(text.prefix(65536))
        let links = try? NSRegularExpression(pattern:#"\]\(\s*<?((?:file://|/|\./|outputs/)[^)\r\n>]+)>?\)"#)
        for m in links?.matches(in:content,range:NSRange(content.startIndex...,in:content)).prefix(32) ?? [] {
            if let r = Range(m.range(at:1),in:content) {
                let raw = String(content[r])
                append(raw.removingPercentEncoding ?? raw,explicit:true)
            }
        }
        for path in paths.prefix(40) { append(path,explicit:false) }
        return result
    }

    public static func isDeliverable(_ path:String, explicit:Bool = true) -> Bool {
        guard path.hasPrefix("/"), clean(path) != nil else { return false }
        let url = URL(fileURLWithPath:path)
        let parts = url.pathComponents.map { $0.lowercased() }
        let exclude: Set<String> = ["node_modules","__pycache__","deriveddata","caches","cache","intermediate","intermediates","scratch","build","tmp-output","keychains","credentials","secrets","id_rsa","id_ed25519"]
        guard !parts.contains(where: { $0.hasPrefix(".") || exclude.contains($0) }),
              explicit || parts.dropLast().contains(where:{["outputs","deliverables","exports"].contains($0)}),
              !["tmp","part","lock","swp","crdownload","p12","key","pem","pfx","keychain-db"].contains(url.pathExtension.lowercased()),
              url.resolvingSymlinksInPath().path == path,
              let properties = try? url.resourceValues(forKeys:[.isRegularFileKey,.isHiddenKey,.isSymbolicLinkKey]) else { return false }
        return properties.isRegularFile == true && properties.isHidden != true && properties.isSymbolicLink != true
    }

    public typealias Context = (used:Int,limit:Int)
    private static func valid(_ used:Any?,_ limit:Any?) -> Context? {
        guard let used = used as? Int, let limit = limit as? Int, limit > 0, used >= 0, used <= limit else { return nil }
        return (used,limit)
    }
    public static func context(fields:[String:Any]) -> Context? {
        guard let obj = (fields["context_window"] ?? fields["contextWindow"]) as? [String:Any] else { return nil }
        let limit = obj["context_window_size"] ?? obj["maxTokens"] ?? obj["max_tokens"]
        if let result = valid(obj["used_tokens"] ?? obj["usedTokens"],limit) { return result }
        if let usage = obj["current_usage"] as? [String:Any],let input = usage["input_tokens"] as? Int,
           input >= 0, input < 100_000_000 {
            let values = ["cache_creation_input_tokens","cache_read_input_tokens","output_tokens"].compactMap { usage[$0] as? Int }
            if values.allSatisfy({ (0..<100_000_000).contains($0) }) { return valid(values.reduce(input,+),limit) }
        }
        return nil
    }
    public static func context(lines: String) -> Context? {
        for line in lines.split(separator:"\n").reversed() {
            guard line.contains("token_count") || line.contains("compacted") || line.contains("context_compact") else { continue }
            guard let entry = try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any] else { continue }
            if entry["type"] as? String == "compacted" { return nil }
            guard entry["type"] as? String == "event_msg", let payload = entry["payload"] as? [String:Any] else { continue }
            if payload["type"] as? String == "context_compacted" { return nil }
            guard payload["type"] as? String == "token_count" else { continue }
            guard let info = payload["info"] as? [String:Any],
                  let usage = info["last_token_usage"] as? [String:Any] else { return nil }
            return valid(usage["total_tokens"],info["model_context_window"])
        }
        return nil
    }
    public static func claudeContext(lines:String, limit:Int) -> Context? {
        guard limit > 0 else { return nil }
        for line in lines.split(separator:"\n").reversed() {
            guard line.contains("compact_boundary") || line.contains("assistant"),
                  let entry = try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any] else { continue }
            if entry["type"] as? String == "system",entry["subtype"] as? String == "compact_boundary" { return nil }
            guard entry["type"] as? String == "assistant", entry["isSidechain"] as? Bool != true else { continue }
            guard let message = entry["message"] as? [String:Any],
                  let usage = message["usage"] as? [String:Any] else { return nil }
            return context(fields:["context_window":["context_window_size":limit,"current_usage":usage]])
        }
        return nil
    }

    private static func transcriptTail(_ path:String,under root:URL) -> String? {
        guard path.hasSuffix(".jsonl"), let file = localFile(path,cwd:nil),
              file.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
              signature(file) != nil, let h = try? FileHandle(forReadingFrom:URL(fileURLWithPath:file)) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), (try? h.seek(toOffset:size-min(size,196608))) != nil,
              let tail = try? h.read(upToCount:196608) else { return nil }
        return String(decoding:tail,as:UTF8.self)
    }

    public static func claudeContext(_ path:String, limit:Int) -> Context? {
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        guard let tail = transcriptTail(path,under:projects) else { return nil }
        return claudeContext(lines:tail,limit:limit)
    }

    public static func codexContext(_ path:String) -> Context? {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        let home = root.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
                                : URL(fileURLWithPath:(root as NSString).expandingTildeInPath)
        guard let tail = transcriptTail(path,under:home.appendingPathComponent("sessions")) else { return nil }
        return context(lines:tail)
    }
}
