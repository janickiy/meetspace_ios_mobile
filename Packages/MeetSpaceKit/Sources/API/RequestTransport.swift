import Foundation
import MeetSpaceCore

public struct NetworkResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let data: Data
    /// Объединяет HTTP-статус, заголовки и полученное тело ответа.
    /// - Parameters:
    ///   - status: Числовой код состояния HTTP-ответа.
    ///   - headers: Поля заголовков HTTP-ответа.
    ///   - data: Байты тела HTTP-ответа.
    public init(status: Int, headers: [String: String] = [:], data: Data = Data()) {
        self.status = status; self.headers = headers.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }; self.data = data
    }
}
public typealias TransferProgress = @Sendable (Double) -> Void

public protocol RequestTransport: Sendable {
    /// Выполняет HTTP-запрос с ограничением объёма ответа и поддержкой загрузки файла.
    /// - Parameters:
    ///   - request: Исходный HTTP-запрос для передачи.
    ///   - limit: Максимальный размер успешного ответа в байтах.
    ///   - uploadFile: Локальный файл для передачи в качестве тела запроса.
    ///   - progress: Обработчик доли переданных данных от 0 до 1.
    func send(_ request: URLRequest, limit: Int, uploadFile: URL?, progress: TransferProgress?) async throws -> NetworkResponse
    /// Отменяет активные запросы транспорта.
    func cancelAll() async
}
public extension RequestTransport {
    /// Предоставляет реализацию отмены для транспорта без учёта активных запросов.
    func cancelAll() async {}
}

/// Общая политика для проверки версии сервера, запросов API и скачивания записей.
final class RejectRedirectsDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    /// Запрещает переход по HTTP-перенаправлению.
    /// - Parameters:
    ///   - session: Сетевая сессия, которой принадлежит задача.
    ///   - task: Сетевая задача, для которой получено событие.
    ///   - response: Ответ сервера с перенаправлением.
    ///   - request: Новый запрос, предложенный URLSession при перенаправлении.
    ///   - completionHandler: Обработчик URLSession, которому передаётся решение о перенаправлении.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Separate ephemeral sessions per client. Cookies and credentials are never managed by URLSession.
public final class URLSessionRequestTransport: RequestTransport, Sendable {
    private let session: URLSession
    private let uploads = BoundedUploadRegistry()
    /// Создаёт HTTP-транспорт с временной конфигурацией URLSession.
    public convenience init() { self.init(configuration: .ephemeral) }
    // Internal injection for deterministic URLProtocol tests; shipped composition uses ephemeral sessions.
    /// Создаёт HTTP-транспорт с заданной конфигурацией сессии.
    /// - Parameter configuration: Конфигурация сетевой сессии.
    init(configuration: URLSessionConfiguration) {
        configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 90
        session = URLSession(configuration: configuration, delegate: RejectRedirectsDelegate(), delegateQueue: nil)
    }
    /// Останавливает сетевую сессию при освобождении транспорта.
    deinit { session.invalidateAndCancel(); uploads.cancelAll() }
    /// Отменяет активные запросы транспорта.
    public func cancelAll() async {
        let tasks = await session.allTasks
        tasks.forEach { $0.cancel() }
        uploads.cancelAll()
    }
    /// Выполняет HTTP-запрос с ограничением объёма ответа и поддержкой загрузки файла.
    /// - Parameters:
    ///   - request: Исходный HTTP-запрос для передачи.
    ///   - limit: Максимальный размер успешного ответа в байтах.
    ///   - uploadFile: Локальный файл для передачи в качестве тела запроса.
    ///   - progress: Обработчик доли переданных данных от 0 до 1.
    public func send(_ request: URLRequest, limit: Int = 2_097_152, uploadFile: URL? = nil,
                     progress: TransferProgress? = nil) async throws -> NetworkResponse {
        guard let url = request.url, SecureEndpointScheme.https.allows(url) else { throw APIError.tls }
        guard limit >= 0 else { throw APIError.invalidResponse }
        try Task.checkCancellation()
        do {
            let response: URLResponse
            let data: Data
            if let uploadFile {
                // Input is an immutable staged file, limited to 10 MiB before the upload starts.
                let upload = BoundedUpload(limit: limit, progress: progress)
                uploads.insert(upload); defer { uploads.remove(upload) }
                (data, response) = try await upload.run(request: request, file: uploadFile, configuration: session.configuration)
            } else {
                let (bytes, incoming) = try await session.bytes(for: request)
                defer { bytes.task.cancel() }
                response = incoming
                // A tiny attachment can still have a larger JSON 401/403 response. Preserve its
                // HTTP status so refresh and permission handling are not hidden by the file limit.
                let success = (incoming as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
                let responseLimit = success ? limit : 65_536
                guard incoming.expectedContentLength <= Int64(responseLimit) else { throw APIError.responseTooLarge }
                var buffer = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard buffer.count < responseLimit else { throw APIError.responseTooLarge }
                    buffer.append(byte)
                    if buffer.count % 65_536 == 0, incoming.expectedContentLength > 0 {
                        progress?(min(1, Double(buffer.count) / Double(incoming.expectedContentLength)))
                    }
                }
                data = buffer
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard !(300...399).contains(http.statusCode) else { throw APIError.redirect }
            let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
                if let key = pair.key as? String { result[key.lowercased()] = String(describing: pair.value) }
            }
            if (200...299).contains(http.statusCode) { progress?(1) }
            return NetworkResponse(status: http.statusCode, headers: headers, data: data)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost: throw APIError.offline
            case .timedOut: throw APIError.timeout
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: throw APIError.tls
            default: throw APIError.invalidResponse
            }
        }
    }
}

public enum EndpointURL {
    /// Формирует адрес API из адреса сервера, сегментов пути и параметров запроса.
    /// - Parameters:
    ///   - origin: Базовый HTTPS-адрес сервера MeetSpace.
    ///   - path: Сегменты пути относительно корня API.
    ///   - query: Параметры строки запроса к API.
    public static func make(_ origin: ServerOrigin, path: [String], query: [URLQueryItem] = []) throws -> URL {
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains(where: { "/\\%?#".contains($0) }) })
        else { throw ClientError.invalidInput }
        let url = (["api", "v1"] + path).reduce(origin.url) { $0.appendingPathComponent($1) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw APIError.invalidResponse }
        if !query.isEmpty { components.queryItems = query }
        guard let result = components.url else { throw APIError.invalidResponse }
        return result
    }
}

/// Преобразует UUID в строку нижнего регистра для пути или тела запроса API.
/// - Parameter id: Идентификатор ресурса или клиента.
func sid(_ id: UUID) -> String { id.uuidString.lowercased() }

/// Проверяет границы страницы и формирует параметры пагинации.
/// - Parameters:
///   - limit: Максимальное число записей на странице.
///   - offset: Число элементов, пропускаемых в начале выборки.
func offsetPagination(limit: Int, offset: Int) throws -> [URLQueryItem] {
    guard (1...100).contains(limit), (0...1_000_000).contains(offset) else { throw ClientError.invalidInput }
    return [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
}

func requireSuccess(_ response: NetworkResponse) throws {
    guard (200...299).contains(response.status) else { throw APIError.httpStatus(response.status) }
}
func decodeJSON<T: Decodable>(_ type: T.Type, from response: NetworkResponse) throws -> T {
    try requireSuccess(response)
    guard response.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else { throw APIError.invalidResponse }
    do { return try WireJSON.decoder().decode(type, from: response.data) }
    catch { throw APIError.invalidResponse }
}
struct ItemResponse<T: Decodable>: Decodable { let item: T }
struct ItemsResponse<T: Decodable>: Decodable { let items: [T] }
struct UserResponse: Decodable { let user: AccountUser }
