import Foundation
import Darwin

/// Extension-side IPC only. Audio samples, account credentials, URLs and WebRTC never enter this API.
public final class BroadcastUploadConnection: @unchecked Sendable {
    private let directory: URL?
    private let lock = NSLock()
    private var socket: BroadcastSocket?
    private var descriptor: BroadcastWire.Descriptor?
    private var finished = false
    private var starting = false
    private var onStop: (@Sendable (ScreenBroadcastStopReason) -> Void)?
    private var lastFrameTimestamp: Int64 = -1
    public var sessionID: UUID? { lock.withLock { descriptor?.sessionID } }

    /// Ищет общий контейнер, в котором приложение публикует параметры сеанса.
    /// - Parameter appGroupIdentifier: Идентификатор App Group, доступной приложению и расширению.
    public init(appGroupIdentifier: String) { directory = BroadcastWire.groupDirectory(appGroupIdentifier) }
    /// Создаёт соединение с явно заданным каталогом для тестов транспорта.
    /// - Parameter directory: Каталог, в котором тест разместил сокет и описание сеанса.
    public init(directory: URL) { self.directory = directory }
    /// Прерывает операции сокета при освобождении соединения.
    deinit { socket?.shutdown() }

    /// Подключается к приложению, подтверждает сеанс и возвращает согласованные ограничения видео.
    /// - Parameter onStop: Обработчик причины вынужденной остановки канала.
    public func start(onStop: @escaping @Sendable (ScreenBroadcastStopReason) -> Void) throws -> ScreenBroadcastConfiguration {
        let allowed = lock.withLock { () -> Bool in
            guard !starting, !finished, socket == nil else { return false }
            starting = true; self.onStop = onStop; return true
        }
        guard allowed else { throw ScreenBroadcastError.alreadyInUse }
        defer { lock.withLock { starting = false } }
        do {
            guard let directory else { throw ScreenBroadcastError.unavailable }
            let descriptor = try BroadcastWire.descriptor(at: directory)
            var address = try BroadcastWire.address(directory)
            let connection = try BroadcastSocket(fd: Darwin.socket(AF_UNIX, SOCK_STREAM, 0))
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(connection.fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard result == 0 else { throw ScreenBroadcastError.connectionLost }
            let installed = lock.withLock { () -> Bool in
                guard !finished else { return false }
                self.descriptor = descriptor; socket = connection; return true
            }
            guard installed else { connection.shutdown(); throw ScreenBroadcastError.staleSession }
            _ = try connection.send(.hello, payload: JSONEncoder().encode(BroadcastWire.Hello(sessionID: descriptor.sessionID, nonce: descriptor.nonce)))
            let (kind, data) = try connection.readPacket(timeout: 3)
            guard kind == .welcome, data.isEmpty, !lock.withLock({ finished }) else { throw ScreenBroadcastError.staleSession }
            observeControls(connection)
            return descriptor.configuration
        } catch {
            terminate((error as? ScreenBroadcastError) == .timedOut ? .timedOut : .hostUnavailable, notify: false)
            throw error
        }
    }

    /// Отправляет кадр без очереди. Возвращает false при превышении частоты кадров или занятом канале.
    /// - Parameter frame: BGRA-кадр текущего сеанса с возрастающей временной меткой.
    @discardableResult public func send(frame: ScreenBroadcastFrame) throws -> Bool {
        let state = try lock.withLock { () throws -> (BroadcastSocket, BroadcastWire.Descriptor)? in
            guard !finished, let socket, let descriptor, frame.sessionID == descriptor.sessionID else { throw ScreenBroadcastError.staleSession }
            try frame.validated(configuration: descriptor.configuration)
            let interval = Int64(1_000_000_000 / descriptor.configuration.maxFrameRate)
            guard lastFrameTimestamp < 0 || frame.timestampNs > lastFrameTimestamp else { throw ScreenBroadcastError.invalidFrame }
            guard lastFrameTimestamp < 0 || frame.timestampNs - lastFrameTimestamp >= interval else { return nil }
            lastFrameTimestamp = frame.timestampNs
            return (socket, descriptor)
        }
        guard let state else { return false }
        do { return try state.0.send(.frame, payload: BroadcastWire.frameData(frame), dropIfBusy: true) }
        catch { terminate(.connectionLost, notify: true); throw error }
    }
    /// Уведомляет принимающее приложение о паузе захвата.
    public func pause() { control(.paused) }
    /// Уведомляет принимающее приложение о возобновлении захвата.
    public func resume() { control(.resumed) }
    /// Передаёт причину завершения приложению и закрывает сокет.
    /// - Parameter reason: Причина окончания демонстрации.
    public func finish(reason: ScreenBroadcastStopReason = .user) {
        let connection = lock.withLock { socket }
        _ = try? connection?.send(.stopped, payload: Data(reason.rawValue.utf8))
        terminate(reason, notify: false)
    }
    /// Отправляет управляющий пакет и завершает соединение при ошибке записи.
    /// - Parameter kind: Вид управляющего сообщения для приложения.
    private func control(_ kind: BroadcastWire.Kind) {
        guard let connection = lock.withLock({ finished ? nil : socket }) else { return }
        do { _ = try connection.send(kind) } catch { terminate(.connectionLost, notify: true) }
    }
    /// Обрабатывает проверки связи в отдельной очереди до закрытия канала или тайм-аута.
    /// - Parameter connection: Соединение, установленное при запуске демонстрации.
    private func observeControls(_ connection: BroadcastSocket) {
        // The reader owns only the socket so deinit can interrupt a pending read.
        DispatchQueue(label: "meetspace.broadcast.extension.control", qos: .userInitiated).async { [weak self] in
            do {
                while !connection.isStopped {
                    let (kind, bytes) = try connection.readPacket(timeout: 5)
                    guard kind == .heartbeat, bytes.isEmpty else { throw ScreenBroadcastError.invalidFrame }
                    // A paused extension still answers liveness; heartbeat writes do not queue behind video.
                    _ = try connection.send(.heartbeat, dropIfBusy: true)
                }
            } catch {
                self?.terminate((error as? ScreenBroadcastError) == .timedOut ? .timedOut : .hostUnavailable, notify: true)
            }
        }
    }
    /// Однократно закрывает сеанс и при необходимости уведомляет обработчик остановки.
    /// - Parameters:
    ///   - reason: Причина завершения соединения.
    ///   - notify: Нужно ли вызвать обработчик, переданный при запуске.
    private func terminate(_ reason: ScreenBroadcastStopReason, notify: Bool) {
        let result = lock.withLock { () -> (BroadcastSocket?, (@Sendable (ScreenBroadcastStopReason) -> Void)?) in
            guard !finished else { return (nil, nil) }
            finished = true
            let result = (socket, notify ? onStop : nil)
            socket = nil; descriptor = nil; onStop = nil
            return result
        }
        result.0?.shutdown(); result.1?(reason)
    }
}
