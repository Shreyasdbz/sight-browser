// SPDX-License-Identifier: MPL-2.0
import LocalAuthentication
import Security

// Isolated-host observer. Match only the production service/account pair, request
// no return data, and keep the observer itself from prompting for authentication.
// macOS may also search a file-based keychain. Disable its legacy UI only for
// this short-lived observer process. Sight keeps its normal OS prompt behavior.
guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { exit(1) }
let context = LAContext()
context.interactionNotAllowed = true
let query: [CFString: Any] = [
  kSecClass: kSecClassGenericPassword,
  kSecAttrService: "Sight Safe Storage",
  kSecAttrAccount: "Sight",
  kSecMatchLimit: kSecMatchLimitOne,
  kSecUseAuthenticationContext: context,
]
switch SecItemCopyMatching(query as CFDictionary, nil) {
case errSecSuccess: exit(0)
case errSecItemNotFound: exit(44)
default: exit(1)
}
