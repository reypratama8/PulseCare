import Foundation
import Security

public enum AppCodeIntegrity {
    public static func check(_ app: URL) -> OSStatus {
        var code: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &code)
        guard createStatus == errSecSuccess, let code else { return createStatus }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(code, flags, nil)
    }
}
