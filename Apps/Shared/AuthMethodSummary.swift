import Foundation

extension AuthMethodReference {
  /// Localized plain text.
  public var summary: String {
    switch self {
    case .password: String(localized: "Password", bundle: #bundle)
    case .key: String(localized: "SSH key", bundle: #bundle)
    case .unsupported:
      String(localized: "Unsupported sign-in method", bundle: #bundle)
    }
  }
}
