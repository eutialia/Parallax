/// Why an SMB request failed. Carries no credential material.
public enum SMBError: Error, Sendable, Equatable {
    /// The server refused the account or its password.
    case signInRefused
    /// The account is signed in and may not open this share or item.
    case permissionDenied
    /// The share, folder or file is not there.
    case notFound
    /// The socket died, never connected, or the host name did not resolve.
    case connectionLost
    /// No reply arrived before the request's deadline.
    case timedOut
    /// The server answered with a refusal that is none of the above.
    case refused(status: UInt32)

    /// Whether the link failed, as opposed to the server answering no.
    public var isTransport: Bool {
        self == .connectionLost || self == .timedOut
    }

    /// The failure an NT status code stands for. The codes are the ones [MS-ERREF] 2.3.1 names.
    init(ntStatus status: UInt32) {
        switch status {
        case 0xC000_006D, // LOGON_FAILURE
             0xC000_006A, // WRONG_PASSWORD
             0xC000_0064, // NO_SUCH_USER
             0xC000_006E, // ACCOUNT_RESTRICTION
             0xC000_006F, // INVALID_LOGON_HOURS
             0xC000_0070, // INVALID_WORKSTATION
             0xC000_0071, // PASSWORD_EXPIRED
             0xC000_0072, // ACCOUNT_DISABLED
             0xC000_015B, // LOGON_TYPE_NOT_GRANTED
             0xC000_0193, // ACCOUNT_EXPIRED
             0xC000_0224, // PASSWORD_MUST_CHANGE
             0xC000_0234: // ACCOUNT_LOCKED_OUT
            self = .signInRefused
        case 0xC000_0022, // ACCESS_DENIED
             0xC000_00CA: // NETWORK_ACCESS_DENIED
            self = .permissionDenied
        case 0xC000_0034, // OBJECT_NAME_NOT_FOUND
             0xC000_003A, // OBJECT_PATH_NOT_FOUND
             0xC000_000F, // NO_SUCH_FILE
             0xC000_0033, // OBJECT_NAME_INVALID
             0xC000_0039, // OBJECT_PATH_INVALID
             0xC000_0103, // NOT_A_DIRECTORY
             0xC000_00CC: // BAD_NETWORK_NAME
            self = .notFound
        default:
            self = .refused(status: status)
        }
    }
}
