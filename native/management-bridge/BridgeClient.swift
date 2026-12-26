import Darwin
import Foundation

struct BridgeCallResult: Equatable {
    let ok: Bool
    let category: BridgeCategory
    let fields: [String: String]
    let elapsedMs: Int
    let requestID: String
}

enum BridgeClientError: Error {
    case invalidConfiguration
    case wrongLocalAccount

    var explanation: String {
        switch self {
        case .invalidConfiguration:
            return "The manager socket, account policy, signature pin, or peer identity is not valid."
        case .wrongLocalAccount:
            return "The manager must run in exampleuser (UID 501)."
        }
    }
}

final class BridgeClient {
    let socketPath: String
    let expectedPeer: AccountIdentity
    let expectedPin: String
    let defaultTimeoutMs: Int

    init(configuration: BridgeConfiguration) throws {
        guard configuration.role == .manager,
              configuration.socketPath.hasPrefix("/"),
              !configuration.socketPath.contains("\0"),
              CodeSignatureIdentity.validPin(configuration.peerPin),
              BridgeAccountPolicy.accountName(for: configuration.peerIdentity.uid) ==
                configuration.peerIdentity.accountName else {
            throw BridgeClientError.invalidConfiguration
        }
        guard BridgeAccountPolicy.currentMatches(configuration.localIdentity) else {
            throw BridgeClientError.wrongLocalAccount
        }
        guard (try? CodeSignatureIdentity.verifySelf(expectedHash: configuration.peerPin)) != nil else {
            throw BridgeClientError.invalidConfiguration
        }
        self.socketPath = configuration.socketPath
        self.expectedPeer = configuration.peerIdentity
        self.expectedPin = configuration.peerPin
        self.defaultTimeoutMs = configuration.requestTimeoutMs
    }

    func call(
        _ operation: BridgeOperation,
        argument: String = "",
        timeoutMs: Int? = nil
    ) -> BridgeCallResult {
        let request: BridgeRequest
        do {
            request = try BridgeRequest(operation: operation, argument: argument)
        } catch {
            return BridgeCallResult(
                ok: false,
                category: .invalidRequest,
                fields: [:],
                elapsedMs: 0,
                requestID: BridgeProtocol.unknownRequestID
            )
        }
        return send(request, timeoutMs: timeoutMs)
    }

    func send(_ request: BridgeRequest, timeoutMs: Int? = nil) -> BridgeCallResult {
        let timeout = max(1, timeoutMs ?? defaultTimeoutMs)
        let start = DispatchTime.now().uptimeNanoseconds
        func elapsed() -> Int {
            Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        func failure(_ category: BridgeCategory, _ fields: [String: String] = [:]) -> BridgeCallResult {
            BridgeCallResult(
                ok: false,
                category: category,
                fields: fields,
                elapsedMs: elapsed(),
                requestID: request.requestID
            )
        }

        var socketInfo = stat()
        guard lstat(socketPath, &socketInfo) == 0 else {
            return failure(.unavailable)
        }
        guard socketInfo.st_uid == expectedPeer.uid else {
            return failure(.wrongAccount)
        }
        guard (socketInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK),
              (socketInfo.st_mode & 0o002) == 0 else {
            return failure(.unavailable)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return failure(.unavailable) }
        defer { close(fd) }

        do {
            try AuthenticatedTransport.configure(fd)
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                return failure(.unavailable)
            }
            let timeoutNanoseconds = UInt64(timeout) * 1_000_000
            let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
            var address = try AuthenticatedTransport.address(socketPath)
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            let connectError = connected == 0 ? 0 : errno
            do {
                try AuthenticatedTransport.completeConnect(
                    fd,
                    result: connected,
                    connectErrno: connectError,
                    timeoutSeconds: UInt64(max(1, (timeout + 999) / 1_000)),
                    until: deadline
                )
            } catch TransportError.timeout {
                return failure(.deadlineExceeded)
            } catch {
                return failure(.unavailable)
            }

            do {
                try AuthenticatedTransport.authenticate(
                    fd,
                    uid: expectedPeer.uid,
                    hash: expectedPin
                )
            } catch TransportError.wrongPeer {
                return failure(.wrongAccount)
            } catch TransportError.timeout {
                return failure(.deadlineExceeded)
            } catch is PeerIdentityError {
                return failure(.authenticationFailed)
            } catch {
                return failure(.unavailable)
            }
            guard let peerName = BridgeAccountPolicy.accountName(for: expectedPeer.uid),
                  peerName == expectedPeer.accountName else {
                return failure(.wrongAccount)
            }

            let frame: Data
            do {
                frame = try request.encode()
            } catch {
                return failure(.invalidRequest)
            }
            do {
                try AuthenticatedTransport.writeFrame(fd, data: frame, until: deadline)
            } catch TransportError.timeout {
                return failure(.deadlineExceeded)
            } catch TransportError.invalidFrame {
                return failure(.invalidRequest)
            } catch {
                return failure(.connectionClosed)
            }

            let responseData: Data
            do {
                responseData = try AuthenticatedTransport.readFrame(
                    fd,
                    timeoutSeconds: UInt64(max(1, (timeout + 999) / 1_000)),
                    until: deadline
                )
            } catch TransportError.timeout {
                return failure(.deadlineExceeded)
            } catch TransportError.invalidFrame {
                return failure(.invalidResponse)
            } catch {
                return failure(.connectionClosed)
            }
            guard !responseData.isEmpty else {
                return failure(.connectionClosed)
            }
            do {
                let response = try BridgeResponse.decode(responseData)
                guard response.requestID == request.requestID else {
                    return failure(.invalidResponse)
                }
                return BridgeCallResult(
                    ok: response.ok,
                    category: response.code,
                    fields: response.fields,
                    elapsedMs: elapsed(),
                    requestID: request.requestID
                )
            } catch {
                return failure(.invalidResponse)
            }
        } catch {
            return failure(.unavailable)
        }
    }
}
