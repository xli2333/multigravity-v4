import Foundation
import CryptoKit

public final class DocumentCacheManager: @unchecked Sendable {
    public static let shared = DocumentCacheManager()

    public struct CachedDocumentEntry: Sendable {
        public let url: URL
        public let etag: String?
        public let fileName: String?

        public init(url: URL, etag: String?, fileName: String?) {
            self.url = url
            self.etag = etag
            self.fileName = fileName
        }
    }

    private struct CachedDocumentMetadata: Codable {
        let etag: String?
        let fileName: String?
        let updatedAt: TimeInterval
    }
    
    private let fileManager = FileManager.default
    private let baseDirectory: URL
    private let mediaDirectory: URL
    private let legacyCacheDirectory: URL
    private let lock = NSLock()
    private var storageNamespace: String = ""
    private let ioQueue = DispatchQueue(label: "com.multigravity.documentcache.io", qos: .utility)
    private let pruneQueue = DispatchQueue(label: "com.multigravity.documentcache.prune", qos: .utility)
    private var lastPruneDate: Date = .distantPast
    private static let maxDiskBytes: Int64 = 256 * 1024 * 1024 // legacy constant retained for compat
    private static let maxRetentionSeconds: TimeInterval = 7 * 24 * 3600
    private static let minPruneIntervalSeconds: TimeInterval = 60

    private static func markExcludedFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private var cacheDirectory: URL {
        lock.lock()
        let ns = storageNamespace
        lock.unlock()
        return directory(forNamespace: ns)
    }

    private func directory(forNamespace ns: String) -> URL {
        if ns.isEmpty {
            return baseDirectory
        }
        let dir = baseDirectory.appendingPathComponent("profiles", isDirectory: true).appendingPathComponent(ns, isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(dir)
        return dir
    }

    public func switchStorageNamespace(_ namespace: String) {
        lock.lock()
        storageNamespace = namespace
        lock.unlock()
        _ = directory(forNamespace: namespace)
    }

    public func clearStorage(forNamespace namespace: String) {
        let dir = directory(forNamespace: namespace)
        if namespace.isEmpty {
            if let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items where item.lastPathComponent != "profiles" && item.lastPathComponent != "wechat_archives" {
                    try? fileManager.removeItem(at: item)
                }
            }
        } else {
            try? fileManager.removeItem(at: dir)
        }
    }
    
    private init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let rootDir = appSupport.appendingPathComponent("MultigravityMediaCache", isDirectory: true)
        let docsDir = rootDir.appendingPathComponent("documents", isDirectory: true)
        let mediaDir = rootDir.appendingPathComponent("media", isDirectory: true)
        try? fileManager.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(rootDir)
        Self.markExcludedFromBackup(docsDir)
        Self.markExcludedFromBackup(mediaDir)
        let baseCaches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory
        self.legacyCacheDirectory = baseCaches.appendingPathComponent("antigravity_documents", isDirectory: true)
        self.baseDirectory = docsDir
        self.mediaDirectory = mediaDir
    }

    /// Produces a stable, host-agnostic cache key so switching between LAN,
    /// Tailscale, Cloudflare, and E2EE Relay always hits the exact same local file.
    public static func canonicalMediaKey(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if let comps = URLComponents(string: trimmed) {
            let pathLower = comps.path.lowercased()
            if pathLower.contains("/api/v1/files/raw") || pathLower.contains("/api/v1/files/content") {
                if let uriParam = comps.queryItems?.first(where: { $0.name == "uri" || $0.name == "path" })?.value,
                   !uriParam.isEmpty {
                    let norm = APIClient.normalizeGatewayFileURI(uriParam)
                    return "gw_file:\(norm.lowercased())"
                }
            }
            if pathLower.hasPrefix("/static/") {
                return "gw_static:\(comps.path)"
            }
            if let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                var clean = comps
                if let items = clean.queryItems, !items.isEmpty {
                    let filtered = items.filter { item in
                        let k = item.name.lowercased()
                        return k != "auth_token" && k != "device_token" && k != "token" && k != "ticket" && k != "preview"
                    }
                    clean.queryItems = filtered.isEmpty ? nil : filtered
                }
                return "url:\(clean.url?.absoluteString ?? trimmed)"
            }
        }

        let norm = APIClient.normalizeGatewayFileURI(trimmed)
        return "gw_file:\(norm.lowercased())"
    }

    private func sha256Hex(_ input: String, prefixLength: Int = 24) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(prefixLength))
    }
    
    private static func cleanFilePath(from raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: candidate),
           let paramUri = comps.queryItems?.first(where: { $0.name == "uri" })?.value,
           !paramUri.isEmpty {
            candidate = paramUri
        }
        candidate = candidate.split(separator: "#", maxSplits: 1).first.map(String.init) ?? candidate
        candidate = candidate.split(separator: "?", maxSplits: 1).first.map(String.init) ?? candidate
        return candidate
    }

    /// Extracts a clean alphanumeric file extension (`[A-Za-z0-9]{1,16}`), ignoring trailing punctuation
    /// or query/fragment noise (e.g. `面板 (dashboard.html)` or `file.html?v=1#top`).
    private static func safeExtension(from raw: String) -> String {
        let candidate = cleanFilePath(from: raw)
        let ext = (candidate as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ext.isEmpty, ext.count <= 16,
              ext.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else {
            return ""
        }
        return ext.lowercased()
    }

    /// Computes deterministic target URL in the permanent cache directory based on canonical uri and file name
    public func cacheFileURL(for uri: String, fileName: String, cascadeId: String? = nil) -> URL {
        cacheFileURL(in: cacheDirectory, for: uri, fileName: fileName, cascadeId: cascadeId, canonical: true)
    }

    private func cacheFileURL(
        in directory: URL,
        for uri: String,
        fileName: String,
        cascadeId: String? = nil,
        canonical: Bool
    ) -> URL {
        let cleanUri = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseKey = canonical ? Self.canonicalMediaKey(for: cleanUri) : cleanUri
        let scopeKey: String
        if let cid = cascadeId?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty, !baseKey.contains(cid) {
            scopeKey = "\(cid)_\(baseKey)"
        } else {
            scopeKey = baseKey
        }
        let hashPrefix = sha256Hex(scopeKey, prefixLength: 16)
        
        let uriExt = Self.safeExtension(from: cleanUri)
        let fileExt = Self.safeExtension(from: fileName)
        let ext = uriExt.isEmpty ? fileExt : uriExt
        let trimmedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase: String
        if !ext.isEmpty && trimmedName.lowercased().hasSuffix(".\(ext)") {
            rawBase = String(trimmedName.dropLast(ext.count + 1))
        } else if !uriExt.isEmpty {
            let uriLast = Self.cleanFilePath(from: cleanUri) as NSString
            let uriName = uriLast.lastPathComponent.removingPercentEncoding ?? uriLast.lastPathComponent
            rawBase = uriName.lowercased().hasSuffix(".\(uriExt)") ? String(uriName.dropLast(uriExt.count + 1)) : trimmedName
        } else {
            rawBase = (trimmedName as NSString).deletingPathExtension
        }
        var sanitizedBase = (rawBase.isEmpty ? "document" : rawBase)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "&", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if sanitizedBase.isEmpty {
            sanitizedBase = "document"
        }
        // Keep base safely below APFS 255-byte NAME_MAX even for 3-4 byte CJK/emoji scalars + suffix + ".cachemeta.json".
        let maxBaseUTF8Bytes = 120
        if sanitizedBase.utf8.count > maxBaseUTF8Bytes {
            var truncated = ""
            var byteCount = 0
            for ch in sanitizedBase {
                let chBytes = String(ch).utf8.count
                if byteCount + chBytes > maxBaseUTF8Bytes { break }
                truncated.append(ch)
                byteCount += chBytes
            }
            sanitizedBase = truncated.isEmpty ? "document" : truncated
        }
        let base = sanitizedBase
        
        let finalFileName = ext.isEmpty ? "\(base)_\(hashPrefix)" : "\(base)_\(hashPrefix).\(ext)"
        return directory.appendingPathComponent(finalFileName)
    }

    private func validExistingFile(at url: URL) -> URL? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? Int64) ?? 0
        return size > 0 ? url : nil
    }

    private func hashTokens(for uri: String, cascadeId: String?) -> [String] {
        let baseKey = Self.canonicalMediaKey(for: uri)
        guard !baseKey.isEmpty else { return [] }
        var tokens: [String] = []
        if let cid = cascadeId?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty, !baseKey.contains(cid) {
            tokens.append("_\(sha256Hex("\(cid)_\(baseKey)", prefixLength: 16))")
        }
        let unscoped = "_\(sha256Hex(baseKey, prefixLength: 16))"
        if !tokens.contains(unscoped) {
            tokens.append(unscoped)
        }
        return tokens
    }
    
    private func metadataURL(for fileURL: URL) -> URL {
        return fileURL.appendingPathExtension("meta.json")
    }

    private func cacheMetadataURL(for fileURL: URL) -> URL {
        return fileURL.appendingPathExtension("cachemeta.json")
    }

    /// Returns true only when `raw` points to an explicit absolute path or remote URL
    /// (e.g. `file:///Users/...`, `/Users/...`, `~/...`, `C:\...`, `https://...`),
    /// and false for relative paths, bare filenames, or single-segment repo-root shortcuts
    /// such as `/AGENTS.md` whose resolution depends on `cascadeId`.
    public static func isExplicitAbsoluteFileURI(_ raw: String) -> Bool {
        var candidate = cleanFilePath(from: raw)
        if candidate.hasPrefix("MEDIA:") {
            candidate = String(candidate.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
        candidate = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'()[]<>"))
        let lower = candidate.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return true
        }
        if lower.hasPrefix("file://~/") || candidate.hasPrefix("~/") || candidate.hasPrefix("~\\") {
            return true
        }
        if lower.hasPrefix("file://") {
            candidate = String(candidate.dropFirst(7))
        }
        if candidate.count >= 3 {
            let chars = Array(candidate)
            if chars[0].isASCII && chars[0].isLetter && chars[1] == ":" && (chars[2] == "/" || chars[2] == "\\") {
                return true
            }
            if chars.count >= 4 && (chars[0] == "/" || chars[0] == "\\") && chars[1].isASCII && chars[1].isLetter && chars[2] == ":" && (chars[3] == "/" || chars[3] == "\\") {
                return true
            }
        }
        if candidate.hasPrefix("/") {
            let components = candidate.split(separator: "/").filter { !$0.isEmpty }
            return components.count >= 2
        }
        return false
    }

    private func readCacheMetadata(for fileURL: URL) -> CachedDocumentMetadata? {
        let metaURL = cacheMetadataURL(for: fileURL)
        guard fileManager.fileExists(atPath: metaURL.path),
              let data = try? Data(contentsOf: metaURL) else {
            return nil
        }
        return try? JSONDecoder().decode(CachedDocumentMetadata.self, from: data)
    }

    private func writeCacheMetadata(_ meta: CachedDocumentMetadata, for fileURL: URL) {
        let metaURL = cacheMetadataURL(for: fileURL)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: metaURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func normalizedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Checks if a valid non-empty cached document exists and returns its URL + stored ETag metadata.
    public func getCachedDocument(for uri: String, fileName: String, cascadeId: String? = nil) -> CachedDocumentEntry? {
        let loadEntry: (URL) -> CachedDocumentEntry? = { url in
            guard self.fileManager.fileExists(atPath: url.path) else { return nil }
            let attributes = try? self.fileManager.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? Int64) ?? 0
            guard size > 0 else { return nil }
            let meta = self.readCacheMetadata(for: url)
            return CachedDocumentEntry(
                url: url,
                etag: self.normalizedNonEmpty(meta?.etag),
                fileName: self.normalizedNonEmpty(meta?.fileName)
            )
        }

        let fileURL = cacheFileURL(for: uri, fileName: fileName, cascadeId: cascadeId)
        if let entry = loadEntry(fileURL) {
            return entry
        }
        // Only fall back to unscoped cache entries for explicit absolute paths / remote URLs;
        // relative paths and bare filenames must stay isolated per conversation.
        if let cid = cascadeId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cid.isEmpty,
           Self.isExplicitAbsoluteFileURI(uri) {
            let unscopedURL = cacheFileURL(for: uri, fileName: fileName, cascadeId: nil)
            if unscopedURL != fileURL, let entry = loadEntry(unscopedURL) {
                return entry
            }
        }
        // Hash-token fallback: matches files auto-downloaded under server Content-Disposition filename
        // even when tapped in Chat under a custom Markdown display label.
        let tokens = hashTokens(for: uri, cascadeId: cascadeId)
        if !tokens.isEmpty,
           let files = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
            for token in tokens {
                if let match = files.first(where: { candidate in
                    let name = candidate.lastPathComponent
                    guard !name.hasSuffix(".meta.json"), !name.hasSuffix(".cachemeta.json") else { return false }
                    return name.contains(token) && validExistingFile(at: candidate) != nil
                }), let entry = loadEntry(match) {
                    return entry
                }
            }
        }
        // Transparent fallback to pre-upgrade Library/Caches directory if present
        let legacyScoped = cacheFileURL(in: legacyCacheDirectory, for: uri, fileName: fileName, cascadeId: cascadeId, canonical: false)
        if let entry = loadEntry(legacyScoped) {
            return entry
        }
        if cascadeId != nil {
            let legacyUnscoped = cacheFileURL(in: legacyCacheDirectory, for: uri, fileName: fileName, cascadeId: nil, canonical: false)
            if let entry = loadEntry(legacyUnscoped) {
                return entry
            }
        }
        return nil
    }
    
    /// Checks if a valid non-empty cached file exists for the given uri/fileName
    public func getCachedFile(for uri: String, fileName: String, cascadeId: String? = nil) -> URL? {
        return getCachedDocument(for: uri, fileName: fileName, cascadeId: cascadeId)?.url
    }

    /// Updates sidecar metadata (e.g. refreshed ETag from a 304 Not Modified response).
    public func updateCachedMetadata(for fileURL: URL, etag: String?, fileName: String? = nil) {
        let existing = readCacheMetadata(for: fileURL)
        let resolvedETag = normalizedNonEmpty(etag) ?? normalizedNonEmpty(existing?.etag)
        let resolvedName = normalizedNonEmpty(fileName) ?? normalizedNonEmpty(existing?.fileName)
        let meta = CachedDocumentMetadata(
            etag: resolvedETag,
            fileName: resolvedName,
            updatedAt: Date().timeIntervalSince1970
        )
        writeCacheMetadata(meta, for: fileURL)
    }
    
    /// Saves a downloaded file into the cache location (along with optional ETag metadata) and returns the cached destination URL
    @discardableResult
    public func saveToCache(
        from sourceURL: URL,
        for uri: String,
        fileName: String,
        cascadeId: String? = nil,
        etag: String? = nil
    ) throws -> URL {
        let destination = cacheFileURL(for: uri, fileName: fileName, cascadeId: cascadeId)
        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: sourceURL, to: destination)
        Self.markExcludedFromBackup(destination)
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: destination.path
        )

        let meta = CachedDocumentMetadata(
            etag: normalizedNonEmpty(etag),
            fileName: normalizedNonEmpty(fileName),
            updatedAt: Date().timeIntervalSince1970
        )
        writeCacheMetadata(meta, for: destination)

        // Clean up any superseded legacy unscoped copy for the same absolute URI.
        if let cid = cascadeId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cid.isEmpty,
           Self.isExplicitAbsoluteFileURI(uri) {
            let legacyURL = cacheFileURL(for: uri, fileName: fileName, cascadeId: nil)
            if legacyURL != destination {
                try? fileManager.removeItem(at: legacyURL)
                try? fileManager.removeItem(at: cacheMetadataURL(for: legacyURL))
            }
        }
        schedulePruneIfNeeded()
        return destination
    }
    
    // MARK: - Markdown Documents Persistent Cache
    
    /// Saves markdown document content and metadata to local disk cache
    @discardableResult
    public func saveMarkdownToCache(
        response: FileContentResponse,
        for uri: String,
        fileName: String,
        cascadeId: String? = nil
    ) throws -> (fileURL: URL, response: FileContentResponse) {
        var resolvedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedName.isEmpty {
            resolvedName = "document.md"
        } else {
            let ext = (resolvedName as NSString).pathExtension.lowercased()
            if !ext.contains("md") && ext != "tex" && ext != "latex" {
                resolvedName = "\(resolvedName).md"
            }
        }
        let fileURL = cacheFileURL(for: uri, fileName: resolvedName, cascadeId: cascadeId)
        guard let data = response.content.data(using: .utf8) else {
            throw NSError(domain: "DocumentCacheManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid markdown content encoding"])
        }
        if fileManager.fileExists(atPath: fileURL.path) {
            try? fileManager.removeItem(at: fileURL)
        }
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Self.markExcludedFromBackup(fileURL)
        
        let meta = metadataURL(for: fileURL)
        if let metaData = try? JSONEncoder().encode(response) {
            if fileManager.fileExists(atPath: meta.path) {
                try? fileManager.removeItem(at: meta)
            }
            try? metaData.write(to: meta, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            Self.markExcludedFromBackup(meta)
        }
        schedulePruneIfNeeded()
        return (fileURL, response)
    }
    
    /// Retrieves cached markdown document content and metadata if available on disk
    public func getCachedMarkdown(
        for uri: String,
        fileName: String,
        cascadeId: String? = nil
    ) -> (fileURL: URL, response: FileContentResponse)? {
        var resolvedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedName.isEmpty {
            resolvedName = "document.md"
        } else {
            let ext = (resolvedName as NSString).pathExtension.lowercased()
            if !ext.contains("md") && ext != "tex" && ext != "latex" {
                resolvedName = "\(resolvedName).md"
            }
        }
        
        let checkCandidate: (URL) -> (fileURL: URL, response: FileContentResponse)? = { url in
            guard self.fileManager.fileExists(atPath: url.path) else { return nil }
            let meta = self.metadataURL(for: url)
            if self.fileManager.fileExists(atPath: meta.path),
               let metaData = try? Data(contentsOf: meta),
               let decoded = try? JSONDecoder().decode(FileContentResponse.self, from: metaData),
               !decoded.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (url, decoded)
            }
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let fallbackResp = FileContentResponse(
                    uri: uri,
                    filename: resolvedName,
                    content: text,
                    summary: nil,
                    requestFeedback: nil,
                    userFacing: nil
                )
                return (url, fallbackResp)
            }
            return nil
        }
        
        let fileURL = cacheFileURL(for: uri, fileName: resolvedName, cascadeId: cascadeId)
        if let hit = checkCandidate(fileURL) {
            return hit
        }
        if let cid = cascadeId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cid.isEmpty,
           Self.isExplicitAbsoluteFileURI(uri) {
            let fallbackURL = cacheFileURL(for: uri, fileName: resolvedName, cascadeId: nil)
            if fallbackURL != fileURL, let hit = checkCandidate(fallbackURL) {
                return hit
            }
        }
        return nil
    }
    
    // MARK: - Permanent Binary Media Cache (Images & Video Posters)

    private func mediaFileURL(for url: URL, namespace: String) -> URL {
        let canonical = Self.canonicalMediaKey(for: url.absoluteString)
        let digest = sha256Hex("\(namespace):\(canonical)", prefixLength: 32)
        return mediaDirectory.appendingPathComponent("\(namespace)_\(digest).bin")
    }

    /// Synchronously reads cached image/poster raw bytes from permanent local disk cache.
    public func cachedMediaData(for url: URL, namespace: String = "img") -> Data? {
        let fileURL = mediaFileURL(for: url, namespace: namespace)
        if fileManager.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
           !data.isEmpty {
            return data
        }
        if namespace == "img",
           let docHit = getCachedFile(for: url.absoluteString, fileName: url.lastPathComponent),
           let data = try? Data(contentsOf: docHit, options: .mappedIfSafe),
           !data.isEmpty {
            return data
        }
        return nil
    }

    /// Asynchronously writes image/poster raw bytes to permanent local disk cache.
    public func saveMediaData(_ data: Data, for url: URL, namespace: String = "img") {
        guard !data.isEmpty else { return }
        let dest = mediaFileURL(for: url, namespace: namespace)
        ioQueue.async {
            if self.fileManager.fileExists(atPath: dest.path) {
                return
            }
            do {
                try data.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                Self.markExcludedFromBackup(dest)
            } catch {
                // Non-fatal: RAM cache still holds the decoded image
            }
        }
    }

    /// Permanent v4 cache: keep downloaded artifacts until the user manually clears local cache.
    public func pruneDiskCache() {
        // Intentionally retained for API compatibility with upstream callers without evicting permanent artifacts.
    }

    private func schedulePruneIfNeeded() {
        // Intentionally no-op: artifacts remain permanently cached until explicit user cleanup.
    }

    // MARK: - Storage Accounting & Explicit Manual Clear

    private func directoryByteSize(_ dir: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  vals.isRegularFile == true,
                  let sz = vals.fileSize else { continue }
            total += Int64(sz)
        }
        return total
    }

    /// Total bytes occupied by permanently cached images, videos, and documents.
    public func totalCacheSizeBytes() -> Int64 {
        directoryByteSize(baseDirectory)
            + directoryByteSize(mediaDirectory)
            + directoryByteSize(legacyCacheDirectory)
    }

    /// Human-readable disk usage string (e.g. "12.4 MB" or "0 KB").
    public func formattedCacheSize() -> String {
        let bytes = totalCacheSizeBytes()
        if bytes <= 0 { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// Explicitly clears all cached documents, videos, images, and posters from disk & RAM.
    public func clearCache() {
        try? fileManager.removeItem(at: baseDirectory)
        try? fileManager.removeItem(at: mediaDirectory)
        try? fileManager.removeItem(at: legacyCacheDirectory)
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(baseDirectory)
        Self.markExcludedFromBackup(mediaDirectory)
        WeChatArchiveCacheManager.shared.clearCache()
        MarkdownImageCache.shared.clearMemory()
        VideoThumbnailCache.shared.clearMemory()
        URLCache.shared.removeAllCachedResponses()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .artifactCacheDidClearAll, object: nil)
        }
    }

    // MARK: - Per-Artifact Inspection & Targeted Local Eviction

    /// Returns the local cached URL and byte size on iPhone if this artifact is currently stored on disk.
    public func localArtifactFileInfo(
        for uri: String,
        fileName: String,
        cascadeId: String? = nil,
        isMarkdown: Bool = false,
        resolvedMediaURL: URL? = nil
    ) -> (url: URL, byteSize: Int64)? {
        let sizeOf: (URL) -> Int64 = { target in
            let attrs = try? self.fileManager.attributesOfItem(atPath: target.path)
            return (attrs?[.size] as? Int64) ?? 0
        }
        if isMarkdown,
           let mdHit = getCachedMarkdown(for: uri, fileName: fileName, cascadeId: cascadeId) {
            let sz = sizeOf(mdHit.fileURL)
            if sz > 0 {
                return (mdHit.fileURL, sz)
            }
        }
        if let docHit = getCachedFile(for: uri, fileName: fileName, cascadeId: cascadeId) {
            let sz = sizeOf(docHit)
            if sz > 0 {
                return (docHit, sz)
            }
        }
        if let mediaURL = resolvedMediaURL,
           let mediaHit = validExistingFile(at: mediaFileURL(for: mediaURL, namespace: "img")) {
            let sz = sizeOf(mediaHit)
            if sz > 0 {
                return (mediaHit, sz)
            }
        }
        return nil
    }

    /// Deletes ONLY this single artifact's cached local files from the iPhone without touching server files or catalog metadata.
    public func evictSingleArtifact(
        uri: String,
        fileName: String,
        cascadeId: String? = nil,
        resolvedMediaURL: URL? = nil
    ) {
        let directCandidates: [URL] = [
            cacheFileURL(for: uri, fileName: fileName, cascadeId: cascadeId),
            cacheFileURL(for: uri, fileName: fileName, cascadeId: nil),
            cacheFileURL(in: legacyCacheDirectory, for: uri, fileName: fileName, cascadeId: cascadeId, canonical: false),
            cacheFileURL(in: legacyCacheDirectory, for: uri, fileName: fileName, cascadeId: nil, canonical: false)
        ]
        for candidate in directCandidates {
            if fileManager.fileExists(atPath: candidate.path) {
                try? fileManager.removeItem(at: candidate)
            }
            let meta = metadataURL(for: candidate)
            if fileManager.fileExists(atPath: meta.path) {
                try? fileManager.removeItem(at: meta)
            }
            let cmeta = cacheMetadataURL(for: candidate)
            if fileManager.fileExists(atPath: cmeta.path) {
                try? fileManager.removeItem(at: cmeta)
            }
        }

        let tokens = hashTokens(for: uri, cascadeId: cascadeId)
        if !tokens.isEmpty {
            for dir in [cacheDirectory, baseDirectory, legacyCacheDirectory] {
                if let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for file in files {
                        let name = file.lastPathComponent
                        if tokens.contains(where: { name.contains($0) }) {
                            try? fileManager.removeItem(at: file)
                        }
                    }
                }
            }
        }

        if let mediaURL = resolvedMediaURL {
            let imgBin = mediaFileURL(for: mediaURL, namespace: "img")
            if fileManager.fileExists(atPath: imgBin.path) {
                try? fileManager.removeItem(at: imgBin)
            }
            MarkdownImageCache.shared.remove(for: mediaURL)
        }
    }
}
