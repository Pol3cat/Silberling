import Foundation

enum RipError: LocalizedError {
    case drive(String), file(String), network(String), encoder(String)

    var errorDescription: String? {
        switch self {
        case .drive(let s), .file(let s), .network(let s), .encoder(let s): return s
        }
    }
}
