//
//  macshader.swift
//  np2kai
//
//  OpenEmuShaders 프레임워크의 FilterChain 및 Slang 컴파일러를
//  C/Objective-C 렌더러(macscrn.m)와 설정 화면(macscrdlg.m)에 노출하는 브리지 계층.
//

import CoreGraphics
import Foundation
import Metal
import OpenEmuShaders

/// Slang 쉐이더 번들 설치, 프리셋 스캔, `#reference` 해석, 컴파일 및 렌더링 상태를 관리한다.
private final class MacShaderManager {
    static let shared = MacShaderManager()

    private var filterChain: FilterChain?
    private var compilerOptions: ShaderCompilerOptions
    private var activeRelativePath: String?

    private static let booleanPresetKeys: Set<String> = [
        "filter_linear",
        "srgb_framebuffer",
        "float_framebuffer",
        "mipmap_input"
    ]

    /// PC-98 400라인 프로그레시브 화면을 480i 인터레이스로 오인식하지 않도록 비활성화할 쉐이더 파라미터 목록.
    private static let interlaceParameterNames: [String] = [
        "interlace_detect",
        "interlace_detect_toggle"
    ]

    private init() {
        let options = ShaderCompilerOptions()
        // Metal 4.0 이상(macOS 27.2 SDK)에서 Compiled.LanguageVersion 예외를 피하기 위해 MSL 2.4를 명시한다.
        options.languageVersion = .version2_4
        options.isCacheDisabled = false
        if let cachesBaseURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let cacheDirectoryURL = cachesBaseURL
                .appendingPathComponent("jp.ne.yui.np2kai", isDirectory: true)
                .appendingPathComponent("shaders", isDirectory: true)
            options.cacheDir = cacheDirectoryURL
        }
        self.compilerOptions = options
    }

    /// `~/Library/Application Support/np2kai/shaders` 디렉터리 URL을 반환한다.
    private func userShadersDirectoryURL() -> URL? {
        guard let appSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupportURL
            .appendingPathComponent("np2kai", isDirectory: true)
            .appendingPathComponent("shaders", isDirectory: true)
    }

    /// 앱 번들 내 기본 쉐이더 리소스 디렉터리(`Contents/Resources/shaders`) URL을 반환한다.
    private func bundledShadersDirectoryURL() -> URL? {
        return Bundle.main.resourceURL?.appendingPathComponent("shaders", isDirectory: true)
    }

    /// Metal 장치로 `FilterChain` 인스턴스를 초기화한다.
    ///
    /// - Parameter device: 렌더링에 사용할 `MTLDevice`.
    /// - Returns: 초기화에 성공하면 `true`.
    func initialize(device: MTLDevice) -> Bool {
        do {
            filterChain = try FilterChain(device: device)
            activeRelativePath = nil
            return true
        } catch {
            NSLog("np2kai: Failed to initialize FilterChain: %@", error.localizedDescription)
            filterChain = nil
            activeRelativePath = nil
            return false
        }
    }

    /// 보유한 `FilterChain` 및 활성 쉐이더 상태를 해제한다.
    func shutdown() {
        activeRelativePath = nil
        filterChain = nil
    }

    /// `~/Library/Application Support/np2kai/shaders` 폴더가 없거나 비어 있으면 번들 기본 쉐이더를 설치한다.
    func ensureDefaultShadersInstalled() {
        guard let destinationURL = userShadersDirectoryURL(),
              let sourceURL = bundledShadersDirectoryURL() else {
            return
        }

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            return
        }

        var isDirectory: ObjCBool = false
        let destinationExists = fileManager.fileExists(atPath: destinationURL.path, isDirectory: &isDirectory)
        if destinationExists && isDirectory.boolValue {
            if !collectPresetRelativePaths(in: destinationURL).isEmpty {
                return
            }
        } else {
            do {
                try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            } catch {
                NSLog("np2kai: Failed to create shaders directory: %@", error.localizedDescription)
                return
            }
        }

        copyDirectoryContentsWithoutOverwrite(from: sourceURL, to: destinationURL)
    }

    /// 번들 디렉터리 내용을 기존 파일 덮어쓰기 없이 대상 디렉터리로 재귀 복사한다.
    ///
    /// - Parameters:
    ///   - sourceDirectory: 복사 원본 디렉터리 URL.
    ///   - destinationDirectory: 복사 대상 디렉터리 URL.
    private func copyDirectoryContentsWithoutOverwrite(from sourceDirectory: URL, to destinationDirectory: URL) {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: sourceDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let sourceStandardizedPath = sourceDirectory.standardizedFileURL.path
        for case let itemURL as URL in enumerator {
            let itemStandardizedPath = itemURL.standardizedFileURL.path
            guard itemStandardizedPath.hasPrefix(sourceStandardizedPath) else {
                continue
            }
            var relativePath = String(itemStandardizedPath.dropFirst(sourceStandardizedPath.count))
            if relativePath.hasPrefix("/") {
                relativePath.removeFirst()
            }
            if relativePath.isEmpty {
                continue
            }

            let targetURL = destinationDirectory.appendingPathComponent(relativePath)
            let resourceValues = try? itemURL.resourceValues(forKeys: [.isDirectoryKey])
            if resourceValues?.isDirectory == true {
                try? fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } else {
                let parentDirectory = targetURL.deletingLastPathComponent()
                try? fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
                if !fileManager.fileExists(atPath: targetURL.path) {
                    do {
                        try fileManager.copyItem(at: itemURL, to: targetURL)
                    } catch {
                        NSLog("np2kai: Failed to copy default shader item '%@': %@", relativePath, error.localizedDescription)
                    }
                }
            }
        }
    }

    /// 지정한 디렉터리 아래의 모든 `.slangp` 파일 상대 경로를 자연 정렬 순서로 수집한다.
    ///
    /// - Parameter rootDirectory: 탐색 기준 디렉터리 URL.
    /// - Returns: 정렬된 상대 경로 문자열 배열.
    private func collectPresetRelativePaths(in rootDirectory: URL) -> [String] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: rootDirectory.path),
              let enumerator = fileManager.enumerator(
                  at: rootDirectory,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let rootStandardizedPath = rootDirectory.standardizedFileURL.path
        var presetPaths: [String] = []

        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "slangp" else {
                continue
            }
            let fileStandardizedPath = fileURL.standardizedFileURL.path
            guard fileStandardizedPath.hasPrefix(rootStandardizedPath) else {
                continue
            }
            var relativePath = String(fileStandardizedPath.dropFirst(rootStandardizedPath.count))
            if relativePath.hasPrefix("/") {
                relativePath.removeFirst()
            }
            if !relativePath.isEmpty {
                presetPaths.append(relativePath)
            }
        }

        return presetPaths.sorted { lhs, rhs in
            lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    /// `shaders` 폴더 내 사용 가능한 모든 `.slangp` 프리셋 목록을 반환한다.
    func availablePresetRelativePaths() -> [String] {
        guard let rootDirectory = userShadersDirectoryURL() else {
            return []
        }
        return collectPresetRelativePaths(in: rootDirectory)
    }

    /// 지정한 `.slangp` 상대 경로를 컴파일하고 `FilterChain`에 적용한다.
    ///
    /// - Parameter relativePath: `shaders` 루트 기준 상대 경로.
    /// - Returns: 적용에 성공하면 `nil`, 실패하면 사용자에게 표시할 오류 메시지 문자열.
    func loadPreset(relativePath: String) -> String? {
        guard let chain = filterChain else {
            return "Metal FilterChain is not initialized."
        }
        guard let rootDirectory = userShadersDirectoryURL() else {
            return "Application Support shaders directory is unavailable."
        }

        let trimmedPath = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            unloadPreset()
            return "No shader preset selected."
        }

        let presetURL = rootDirectory.appendingPathComponent(trimmedPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: presetURL.path) else {
            unloadPreset()
            return "Shader preset not found: \(trimmedPath)"
        }

        var temporaryPresetURL: URL?
        defer {
            if let temporaryURL = temporaryPresetURL {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        }

        do {
            let loadableURL: URL
            if let normalizedURL = try buildNormalizedPresetIfNeeded(for: presetURL) {
                temporaryPresetURL = normalizedURL
                loadableURL = normalizedURL
            } else {
                loadableURL = presetURL
            }

            try chain.setShader(fromURL: loadableURL, options: compilerOptions)
            applyProgressiveDisplayDefaults(to: chain)
            activeRelativePath = trimmedPath
            return nil
        } catch {
            chain.hasShader = false
            activeRelativePath = nil
            return error.localizedDescription
        }
    }

    /// 현재 로드된 Slang 쉐이더를 비활성화한다.
    func unloadPreset() {
        filterChain?.hasShader = false
        activeRelativePath = nil
    }

    /// PC-98 프로그레시브(640×400 / WAB) 출력에서 인터레이스 자동 감지(200/480i 격행·밥 디인터레이싱)로 인한
    /// 세로 해상도 저하와 프레임 떨림을 방지하기 위해 인터레이스 파라미터를 `0.0`으로 고정한다.
    ///
    /// - Parameter chain: 방금 쉐이더를 로드한 `FilterChain` 인스턴스.
    private func applyProgressiveDisplayDefaults(to chain: FilterChain) {
        for parameterName in Self.interlaceParameterNames {
            chain.setValue(0.0, forParameterName: parameterName)
        }
    }

    /// 현재 유효한 Slang 쉐이더가 로드되어 있는지 반환한다.
    var isActive: Bool {
        return (filterChain?.hasShader == true) && (activeRelativePath != nil)
    }

    /// 원본 텍스처에 현재 Slang 쉐이더를 적용해 렌더 패스에 인코딩한다.
    ///
    /// - Parameters:
    ///   - sourceTexture: 입력 PC-98 / WAB 텍스처.
    ///   - sourceWidth: 입력 너비(픽셀).
    ///   - sourceHeight: 입력 높이(픽셀).
    ///   - drawableSize: 출력 drawable 크기(픽셀).
    ///   - commandBuffer: 현재 프레임의 Metal 커맨드 버퍼.
    ///   - renderPassDescriptor: 최종 drawable 렌더 패스 서술자.
    /// - Returns: 정상 인코딩 시 `true`.
    func render(sourceTexture: MTLTexture,
                sourceWidth: Int,
                sourceHeight: Int,
                drawableSize: CGSize,
                commandBuffer: MTLCommandBuffer,
                renderPassDescriptor: MTLRenderPassDescriptor) -> Bool {
        guard let chain = filterChain, chain.hasShader else {
            return false
        }
        guard sourceWidth > 0, sourceHeight > 0, drawableSize.width > 0, drawableSize.height > 0 else {
            return false
        }

        let sourceRect = CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        let aspectSize = CGSize(width: sourceWidth, height: sourceHeight)
        chain.setSourceRect(sourceRect, aspect: aspectSize)
        chain.drawableSize = drawableSize
        chain.render(
            sourceTexture: sourceTexture,
            commandBuffer: commandBuffer,
            renderPassDescriptor: renderPassDescriptor,
            flipVertically: false
        )
        return true
    }

    // MARK: - `.slangp` `#reference` 및 경로 호환성 전처리

    /// OpenEmuShaders의 `ShaderConfigSerialization`이 직접 처리하지 못하는
    /// `#reference` 지시문, 역슬래시(`\`), `"0"`/`"1"` 불리언, 공백 포함 경로를 감지해 정규화된 임시 `.slangp`를 생성한다.
    ///
    /// - Parameter presetURL: 원본 `.slangp` 파일 URL.
    /// - Returns: 전처리가 필요한 경우 임시 `.slangp` URL, 원본 그대로 사용 가능하면 `nil`.
    private func buildNormalizedPresetIfNeeded(for presetURL: URL) throws -> URL? {
        let rawText = try String(contentsOf: presetURL, encoding: .utf8)
        let needsNormalization = rawText.contains("#reference")
            || rawText.contains("\\")
            || containsNumericBooleanOrSpacedPath(in: rawText)
        if !needsNormalization {
            return nil
        }

        var visitedPaths = Set<String>()
        let resolvedValues = try resolvePresetEntries(at: presetURL, visitedPaths: &visitedPaths)

        var outputLines: [String] = []
        for (key, value) in resolvedValues.sorted(by: { $0.key < $1.key }) {
            let sanitizedValue = value.replacingOccurrences(of: "\"", with: "")
            outputLines.append("\(key) = \"\(sanitizedValue)\"")
        }

        let tempFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("np2kai_preset_\(UUID().uuidString).slangp")
        try outputLines.joined(separator: "\n").write(to: tempFileURL, atomically: true, encoding: .utf8)
        return tempFileURL
    }

    /// 프리셋 텍스트에 `"0"`/`"1"` 형태의 불리언 값이나 공백 포함 경로가 있는지 확인한다.
    private func containsNumericBooleanOrSpacedPath(in presetText: String) -> Bool {
        for line in presetText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
                continue
            }
            guard let equalsIndex = trimmed.firstIndex(of: "=") else {
                continue
            }
            let key = trimmed[..<equalsIndex].trimmingCharacters(in: .whitespaces)
            let rawValue = parsePresetValue(String(trimmed[trimmed.index(after: equalsIndex)...]))
            if isShaderPassPathKey(key) && rawValue.contains(" ") {
                return true
            }
            if isBooleanEntryKey(key) && (rawValue == "0" || rawValue == "1") {
                return true
            }
        }
        return false
    }

    /// `#reference` 체인을 재귀적으로 해석하여 병합된 키-값 사전을 생성한다.
    private func resolvePresetEntries(at presetURL: URL, visitedPaths: inout Set<String>) throws -> [String: String] {
        let canonicalPath = presetURL.standardizedFileURL.path
        guard !visitedPaths.contains(canonicalPath) else {
            return [:]
        }
        visitedPaths.insert(canonicalPath)

        let rawText = try String(contentsOf: presetURL, encoding: .utf8)
        let baseDirectory = presetURL.deletingLastPathComponent()

        var mergedEntries: [String: String] = [:]
        var localEntries: [String: String] = [:]

        for line in rawText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("//") {
                continue
            }

            if trimmed.hasPrefix("#reference") {
                let referenceArgument = String(trimmed.dropFirst("#reference".count)).trimmingCharacters(in: .whitespaces)
                let referenceRelativePath = parsePresetValue(referenceArgument).replacingOccurrences(of: "\\", with: "/")
                if !referenceRelativePath.isEmpty {
                    let referencedURL = URL(fileURLWithPath: referenceRelativePath, relativeTo: baseDirectory).standardizedFileURL
                    if let parentEntries = try? resolvePresetEntries(at: referencedURL, visitedPaths: &visitedPaths) {
                        for (key, value) in parentEntries {
                            mergedEntries[key] = value
                        }
                    }
                }
                continue
            }

            if trimmed.hasPrefix("#") {
                continue
            }

            guard let equalsIndex = trimmed.firstIndex(of: "=") else {
                continue
            }
            let key = trimmed[..<equalsIndex].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else {
                continue
            }
            let value = parsePresetValue(String(trimmed[trimmed.index(after: equalsIndex)...]))
            localEntries[key] = value
        }

        // 현재 프리셋의 텍스처 이름 목록을 파악해 LUT 경로를 절대 file:// URL로 정규화한다.
        let effectiveTexturesList = localEntries["textures"] ?? mergedEntries["textures"] ?? ""
        let textureNames = Set(
            effectiveTexturesList
                .split(separator: ";")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        )

        for (key, rawValue) in localEntries {
            var normalizedValue = rawValue
            if isShaderPassPathKey(key) || textureNames.contains(key) {
                let posixPath = rawValue.replacingOccurrences(of: "\\", with: "/")
                let resolvedFileURL = URL(fileURLWithPath: posixPath, relativeTo: baseDirectory).standardizedFileURL
                normalizedValue = resolvedFileURL.absoluteString
            } else if isBooleanEntryKey(key) {
                if rawValue == "1" {
                    normalizedValue = "true"
                } else if rawValue == "0" {
                    normalizedValue = "false"
                }
            }
            mergedEntries[key] = normalizedValue
        }

        return mergedEntries
    }

    private func isShaderPassPathKey(_ key: String) -> Bool {
        guard key.hasPrefix("shader"), key.count > "shader".count else {
            return false
        }
        let suffix = key.dropFirst("shader".count)
        return suffix.allSatisfy { $0.isNumber }
    }

    private func isBooleanEntryKey(_ key: String) -> Bool {
        if Self.booleanPresetKeys.contains(where: { key.hasPrefix($0) }) {
            return true
        }
        return key.hasSuffix("_linear") || key.hasSuffix("_mipmap")
    }

    private func parsePresetValue(_ rawRightHandSide: String) -> String {
        let trimmed = rawRightHandSide.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") {
            let afterOpeningQuote = trimmed.index(after: trimmed.startIndex)
            if let closingQuote = trimmed[afterOpeningQuote...].firstIndex(of: "\"") {
                return String(trimmed[afterOpeningQuote..<closingQuote])
            }
            return String(trimmed[afterOpeningQuote...])
        }
        if let commentStart = trimmed.firstIndex(of: "#") {
            return trimmed[..<commentStart].trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }
}

// MARK: - C/Objective-C ABI Exports

@_cdecl("macshader_initialize")
public func macshader_initialize(_ metalDevice: UnsafeMutableRawPointer?) -> Bool {
    guard let metalDevice else {
        return false
    }
    let deviceObject = Unmanaged<AnyObject>.fromOpaque(metalDevice).takeUnretainedValue()
    guard let device = deviceObject as? MTLDevice else {
        return false
    }
    return MacShaderManager.shared.initialize(device: device)
}

@_cdecl("macshader_shutdown")
public func macshader_shutdown() {
    MacShaderManager.shared.shutdown()
}

@_cdecl("macshader_ensure_default_shaders")
public func macshader_ensure_default_shaders() {
    MacShaderManager.shared.ensureDefaultShadersInstalled()
}

public typealias MacShaderEnumCallback = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void

@_cdecl("macshader_enumerate_presets")
public func macshader_enumerate_presets(_ callback: MacShaderEnumCallback?, _ context: UnsafeMutableRawPointer?) {
    guard let callback else {
        return
    }
    let presetPaths = MacShaderManager.shared.availablePresetRelativePaths()
    for relativePath in presetPaths {
        relativePath.withCString { cString in
            callback(cString, context)
        }
    }
}

@_cdecl("macshader_load_preset")
public func macshader_load_preset(_ relativePath: UnsafePointer<CChar>?,
                                  _ errorBuffer: UnsafeMutablePointer<CChar>?,
                                  _ errorBufferSize: Int) -> Bool {
    if let errorBuffer, errorBufferSize > 0 {
        errorBuffer[0] = 0
    }
    guard let relativePath else {
        return false
    }
    let pathString = String(cString: relativePath)
    if let errorMessage = MacShaderManager.shared.loadPreset(relativePath: pathString) {
        if let errorBuffer, errorBufferSize > 0 {
            let utf8Bytes = Array(errorMessage.utf8.prefix(errorBufferSize - 1))
            for index in 0..<utf8Bytes.count {
                errorBuffer[index] = CChar(bitPattern: utf8Bytes[index])
            }
            errorBuffer[utf8Bytes.count] = 0
        }
        return false
    }
    return true
}

@_cdecl("macshader_unload")
public func macshader_unload() {
    MacShaderManager.shared.unloadPreset()
}

@_cdecl("macshader_is_active")
public func macshader_is_active() -> Bool {
    return MacShaderManager.shared.isActive
}

@_cdecl("macshader_render")
public func macshader_render(_ sourceTexture: UnsafeMutableRawPointer?,
                             _ sourceWidth: Int32,
                             _ sourceHeight: Int32,
                             _ drawableWidth: Double,
                             _ drawableHeight: Double,
                             _ commandBuffer: UnsafeMutableRawPointer?,
                             _ renderPassDescriptor: UnsafeMutableRawPointer?) -> Bool {
    guard let sourceTexture, let commandBuffer, let renderPassDescriptor else {
        return false
    }
    let textureObj = Unmanaged<AnyObject>.fromOpaque(sourceTexture).takeUnretainedValue()
    let commandBufferObj = Unmanaged<AnyObject>.fromOpaque(commandBuffer).takeUnretainedValue()
    let descriptorObj = Unmanaged<AnyObject>.fromOpaque(renderPassDescriptor).takeUnretainedValue()

    guard let mtlTexture = textureObj as? MTLTexture,
          let mtlCommandBuffer = commandBufferObj as? MTLCommandBuffer,
          let mtlRenderPassDescriptor = descriptorObj as? MTLRenderPassDescriptor else {
        return false
    }

    return MacShaderManager.shared.render(
        sourceTexture: mtlTexture,
        sourceWidth: Int(sourceWidth),
        sourceHeight: Int(sourceHeight),
        drawableSize: CGSize(width: drawableWidth, height: drawableHeight),
        commandBuffer: mtlCommandBuffer,
        renderPassDescriptor: mtlRenderPassDescriptor
    )
}
