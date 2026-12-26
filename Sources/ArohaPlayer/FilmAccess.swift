import ArohaCore
import Foundation

/// How FFmpeg gets at a film and the files beside it, for the player and for the readers that work next to it, and how
/// whoever else fetches a film signs in.
///
/// The login goes into the address, and only for the film's own server: FFmpeg answers that server's question with it and
/// forgets it on the way to any other. A header would go along with every redirect and to every external file.
public struct FilmAccess: Sendable {
    let film: URL
    let headers: [String: String]
    let login: StreamLogin?

    init(_ request: PlaybackRequest) {
        film = request.url; headers = request.headers; login = request.login
    }

    public init(_ source: PlaybackSource) {
        film = source.url; headers = source.headers; login = source.login
    }

    /// `address` as FFmpeg is to get it. For nobody else: the password is in it.
    func address(_ address: String) -> String {
        guard let login, let url = URL(string: address), url.user == nil, isFilmsServer(url),
              let start = address.range(of: "://")?.upperBound else { return address }
        return address[..<start] + Self.written(login) + address[start...]
    }

    func address(_ url: URL) -> String { address(url.absoluteString) }

    func isFilmsServer(_ url: URL) -> Bool { Self.isSameServer(url, film) }

    /// Another port is another server.
    public static func isSameServer(_ one: URL, _ other: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        guard let host = one.host, let scheme = one.scheme else { return false }
        return host.lowercased() == other.host?.lowercased() && scheme.lowercased() == other.scheme?.lowercased() && port(one) == port(other)
    }

    /// For `URLSession`, which asks before it signs in: the film's own server gets the login, once.
    public func answer(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        var asking = URLComponents()
        (asking.scheme, asking.host, asking.port) = (space.protocol, space.host, space.port)
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod),
              challenge.previousFailureCount == 0, let login, let url = asking.url, isFilmsServer(url) else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(user: login.user, password: login.password, persistence: .none))
    }

    // MARK: What mpv repeats

    /// How the login looks where mpv repeats an address: as it was given, or unescaped.
    var traces: [String] { login.map { [Self.written($0), "\($0.user):\($0.password)@"] } ?? [] }

    /// What mpv says, without `traces` and without a login that was typed into an address.
    static func cleaned(_ text: String, of traces: Set<String>) -> String {
        guard text.contains("@") else { return text }
        return traces.reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
            .replacingOccurrences(of: #"://[^/\s"]+@"#, with: "://", options: .regularExpression)
    }

    private static func written(_ login: StreamLogin) -> String {
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
        return encoded(login.user) + ":" + encoded(login.password) + "@"
    }
    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
}

final class FilmSignIn: NSObject, URLSessionTaskDelegate {
    private let access: FilmAccess
    init(_ access: FilmAccess) { self.access = access }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) { access.answer(challenge) }
}
