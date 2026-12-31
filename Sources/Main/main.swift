import App
import Foundation

do {
    try await serve(Settings())
} catch {
    FileHandle.standardError.write(Data("The server stopped: \(error)\n".utf8))
    exit(1)
}
