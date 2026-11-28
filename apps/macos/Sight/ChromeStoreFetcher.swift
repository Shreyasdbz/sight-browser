// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore

/// Downloads one explicitly requested package without cookies or tracking.
final class ChromeStoreFetcher: NSObject, URLSessionTaskDelegate, Sendable {
  enum Failure: Error { case invalidResponse, noPackageAvailable, packageTooLarge }

  static func request(for listing: ChromeWebStoreListing) -> URLRequest? {
    var endpoint = URLComponents()
    endpoint.scheme = "https"
    endpoint.host = "clients2.google.com"
    endpoint.path = "/service/update2/crx"
    endpoint.queryItems = [
      .init(name: "response", value: "redirect"),
      .init(name: "acceptformat", value: "crx3"),
      .init(name: "prodversion", value: "159.0.8154.34"),
      .init(name: "x", value: "id=\(listing.id)&uc"),
    ]
    guard let url = endpoint.url else { return nil }
    var request = URLRequest(url: url)
    request.setValue("Sight", forHTTPHeaderField: "User-Agent")
    return request
  }

  static func allowsResponse(from url: URL?) -> Bool {
    guard let url, url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil, let host = url.host?.lowercased()
    else { return false }
    return host == "clients2.google.com" || host == "clients2.googleusercontent.com"
      || host.hasSuffix(".gvt1.com")
  }

  func fetch(_ listing: ChromeWebStoreListing, developerKeyHash: Data? = nil) async throws
    -> VerifiedCRX
  {
    guard let request = Self.request(for: listing) else { throw Failure.invalidResponse }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForResource = 120
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    try Self.validate(response)
    let limit = VerifiedCRX.maximumPackageSize
    guard response.expectedContentLength <= limit else { throw Failure.packageTooLarge }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw Failure.packageTooLarge }
      data.append(byte)
    }
    return try VerifiedCRX(data: data, listing: listing, developerKeyHash: developerKeyHash)
  }

  static func validate(_ response: URLResponse) throws {
    guard let response = response as? HTTPURLResponse, allowsResponse(from: response.url)
    else { throw Failure.invalidResponse }
    if response.statusCode == 204 { throw Failure.noPackageAvailable }
    guard response.statusCode == 200 else { throw Failure.invalidResponse }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(Self.allowsResponse(from: request.url) ? request : nil)
  }
}
