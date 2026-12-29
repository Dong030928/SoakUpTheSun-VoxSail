// This helper is invoked explicitly, once, by Scripts/signing.sh setup.
// Only the public certificate is written to the app's support directory.
import Foundation
import Security

private let label = "VoxSail Local Code Signing (net.voxsail.mac)"
private let home = FileManager.default.homeDirectoryForCurrentUser
private let login = home.appendingPathComponent("Library/Keychains/login.keychain-db")

private func fail(_ description: String) -> Never {
    FileHandle.standardError.write(Data((description + "\n").utf8))
    exit(1)
}

private func check(_ status: OSStatus, _ description: String) {
    if status != errSecSuccess {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        fail("\(description)（\(reason)）")
    }
}

/// System OpenSSL creates the key and the self-signed certificate in the
/// same anonymous pipe. Never put a key or passphrase in argv or a file.
private func generate() throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    process.arguments = [
        "req", "-batch", "-new", "-x509", "-newkey", "rsa:3072", "-sha256",
        "-config", "/etc/ssl/openssl.cnf", "-nodes", "-keyout", "/dev/stdout",
        "-subj", "/CN=" + label, "-days", "3650",
        "-addext", "basicConstraints=critical,CA:FALSE",
        "-addext", "keyUsage=critical,digitalSignature",
        "-addext", "extendedKeyUsage=critical,codeSigning",
    ]
    process.environment = ["PATH": "/usr/bin:/bin"]
    let out = Pipe()
    process.standardOutput = out
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let pem = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, pem.count < 32_768,
          pem.range(of: Data("PRIVATE KEY-----".utf8)) != nil,
          pem.range(of: Data("-----BEGIN CERTIFICATE-----".utf8)) != nil
    else { fail("系统工具未生成完整的代码签名材料，未导入。") }
    return pem
}

private func create() throws {
    let probe = CommandLine.arguments.dropFirst() == ["--probe"]
    guard probe || CommandLine.arguments.dropFirst() == ["--create"] else { fail("请从 Scripts/signing.sh setup 运行。") }
    var chain: SecKeychain?
    if !probe {
        check(SecKeychainOpen(login.path, &chain), "无法打开登录钥匙串")
        guard let chain else { fail("未找到登录钥匙串。") }
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate, kSecMatchSearchList: [chain],
            kSecAttrLabel: label, kSecMatchLimit: kSecMatchLimitOne,
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        guard status == errSecItemNotFound else { fail("已有同名证书或无法核对钥匙串，停止创建。") }
    }
    var tool: SecTrustedApplication?
    check(SecTrustedApplicationCreateFromPath("/usr/bin/codesign", &tool), "无法定位系统签名工具")
    guard let tool else { fail("未找到系统签名工具。") }
    var access: SecAccess?
    check(SecAccessCreate(label as CFString, [tool] as CFArray, &access), "无法限制签名工具")
    guard let access else { fail("未能设置密钥访问限制。") }
    // Explicit attributes opt out of the default extractable key. A probe
    // imports transient objects only and never opens the login keychain.
    let usage = [kSecAttrCanSign] as CFArray
    let attributes = (probe ? [kSecAttrIsSensitive] : [kSecAttrIsPermanent, kSecAttrIsSensitive]) as CFArray
    var options = SecItemImportExportKeyParameters()
    options.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
    options.keyUsage = .passUnretained(usage)
    options.keyAttributes = .passUnretained(attributes)
    if !probe { options.accessRef = .passUnretained(access) }
    var input = SecExternalFormat.formatPEMSequence
    var type = SecExternalItemType.itemTypeAggregate
    var imported: CFArray?
    var pem = try generate()
    defer { pem.resetBytes(in: pem.startIndex..<pem.endIndex) }
    let result = withExtendedLifetime((access, usage, attributes)) {
        SecItemImport(pem as CFData, nil, &input, &type, [], &options, chain, &imported)
    }
    check(result, "导入签名材料失败")
    guard let objects = imported as? [AnyObject], objects.count == 2,
          let key = objects.first(where: { CFGetTypeID($0) == SecKeyGetTypeID() }),
          let certificate = objects.first(where: { CFGetTypeID($0) == SecCertificateGetTypeID() })
    else { fail("导入结果不完整，请检查登录钥匙串。") }
    let cert = certificate as! SecCertificate
    guard SecCertificateCopySubjectSummary(cert) as String? == label,
          let attr = SecKeyCopyAttributes(key as! SecKey) as? [CFString:Any],
          attr[kSecAttrIsExtractable] as? Bool == false, attr[kSecAttrCanSign] as? Bool == true
    else { fail("无法确认新密钥的签名用途或不可导出属性，请检查钥匙串。") }
    if let chain {
        var identity: SecIdentity?
        check(SecIdentityCreateWithCertificate(chain, cert, &identity), "无法匹配证书与签名密钥")
        print("已在登录钥匙串创建声帆签名身份。密钥不可导出，未更改信任设置。")
    } else {
        print("已验证一次性签名材料的格式与密钥属性。未写入钥匙串。")
    }
}

do { try create() } catch { fail("未能准备签名身份。请检查本机 macOS 构建工具。") }
