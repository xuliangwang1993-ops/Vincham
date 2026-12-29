import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// iOS 18+ AutoFill Credential Provider Extension serving one-time codes (TOTP)
/// from Vincham Port's shared App Group vault (group.com.soundtitle.soundtitle).
@available(iOS 18.0, *)
final class CredentialProviderViewController: ASCredentialProviderViewController {
  private static let appGroupSuite = "group.com.soundtitle.soundtitle"
  private static let syncedAccountsKey = "vincham.port.autofill_totp_accounts_v1"

  private struct SyncedTotpAccount: Decodable {
    let issuer: String
    let accountName: String
    let secretBase32: String
    let digits: Int
    let period: Int
    let algorithm: String
  }

  private var accounts: [SyncedTotpAccount] = []
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)

  override func viewDidLoad() {
    super.viewDidLoad()
    accounts = loadAccounts()
    view.backgroundColor = .systemBackground
    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.dataSource = self
    tableView.delegate = self
    view.addSubview(tableView)
    NSLayoutConstraint.activate([
      tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    accounts = loadAccounts()
    tableView.reloadData()
  }

  override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
    guard let otpReq = credentialRequest as? ASOneTimeCodeCredentialRequest else {
      extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
      return
    }
    let identity = otpReq.credentialIdentity
    if let match = loadAccounts().first(where: { $0.accountName == identity.user || $0.issuer == identity.label }),
       let code = Self.generateTotp(secretBase32: match.secretBase32, digits: match.digits, period: match.period) {
      extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code))
      return
    }
    extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
  }

  private func loadAccounts() -> [SyncedTotpAccount] {
    let defaults = UserDefaults(suiteName: Self.appGroupSuite) ?? .standard
    guard let data = defaults.data(forKey: Self.syncedAccountsKey),
          let decoded = try? JSONDecoder().decode([SyncedTotpAccount].self, from: data) else {
      return []
    }
    return decoded
  }

  private static func decodeBase32(_ input: String) -> Data {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var out = Data()
    var buffer: UInt32 = 0
    var bitsLeft = 0
    for ch in input.uppercased() {
      guard let idx = alphabet.firstIndex(of: ch) else { continue }
      buffer = (buffer << 5) | UInt32(idx)
      bitsLeft += 5
      if bitsLeft >= 8 {
        out.append(UInt8((buffer >> (bitsLeft - 8)) & 0xff))
        bitsLeft -= 8
      }
    }
    return out
  }

  private static func generateTotp(secretBase32: String, digits: Int = 6, period: Int = 30) -> String? {
    let keyData = decodeBase32(secretBase32)
    guard !keyData.isEmpty else { return nil }
    let counter = UInt64(Date().timeIntervalSince1970) / UInt64(max(1, period))
    var bigEndianCounter = counter.bigEndian
    let msg = Data(bytes: &bigEndianCounter, count: MemoryLayout<UInt64>.size)
    let mac = HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: SymmetricKey(data: keyData))
    let hash = Array(mac)
    let offset = Int(hash[hash.count - 1] & 0x0f)
    let binary =
      (UInt32(hash[offset] & 0x7f) << 24) |
      (UInt32(hash[offset + 1] & 0xff) << 16) |
      (UInt32(hash[offset + 2] & 0xff) << 8) |
      UInt32(hash[offset + 3] & 0xff)
    let mod = UInt32(pow(10.0, Double(digits == 8 ? 8 : 6)))
    return String(format: "%0\(digits == 8 ? 8 : 6)u", binary % mod)
  }
}

@available(iOS 18.0, *)
extension CredentialProviderViewController: UITableViewDataSource, UITableViewDelegate {
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    accounts.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: "totp")
    let acc = accounts[indexPath.row]
    let code = Self.generateTotp(secretBase32: acc.secretBase32, digits: acc.digits, period: acc.period) ?? "------"
    cell.textLabel?.text = acc.issuer.isEmpty ? acc.accountName : "\(acc.issuer) · \(acc.accountName)"
    cell.detailTextLabel?.text = "验证码：\(code)"
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    let acc = accounts[indexPath.row]
    if let code = Self.generateTotp(secretBase32: acc.secretBase32, digits: acc.digits, period: acc.period) {
      extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code))
    }
  }
}
