import CocoaLumberjackSwift
import Foundation

public enum CodexLog {
    public enum ExportError: LocalizedError {
        case noLogFiles

        public var errorDescription: String? {
            switch self {
            case .noLogFiles:
                return "No log files are available yet."
            }
        }
    }

    private static let bootstrap = CodexLogBootstrap()

    public static func configure() {
        bootstrap.configure()
    }

    public static var logFilePaths: [String] {
        bootstrap.logFilePaths
    }

    public static func makeExportFile() throws -> URL {
        try bootstrap.makeExportFile()
    }

    public static func debug(_ message: @autoclosure () -> String) {
        DDLogDebug("\(message())")
    }

    public static func info(_ message: @autoclosure () -> String) {
        DDLogInfo("\(message())")
    }

    public static func warning(_ message: @autoclosure () -> String) {
        DDLogWarn("\(message())")
    }

    public static func error(_ message: @autoclosure () -> String) {
        DDLogError("\(message())")
    }

    public static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(error.localizedDescription) [\(nsError.domain) \(nsError.code)]"
    }
}

private final class CodexLogBootstrap: @unchecked Sendable {
    private let lock = NSLock()
    private var didConfigure = false
    private var fileLogger: DDFileLogger?

    var logFilePaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return fileLogger?.logFileManager.sortedLogFilePaths ?? []
    }

    func makeExportFile() throws -> URL {
        DDLog.flushLog()
        let filePaths = logFilePaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !filePaths.isEmpty else {
            throw CodexLog.ExportError.noLogFiles
        }

        let exportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexMobile-Logs-\(Int(Date().timeIntervalSince1970)).log")
        var exportData = Data()

        append("CodexMobile Logs\n", to: &exportData)
        append("Generated: \(Date().ISO8601Format())\n\n", to: &exportData)

        for filePath in filePaths {
            let fileURL = URL(fileURLWithPath: filePath)
            append("===== \(fileURL.lastPathComponent) =====\n", to: &exportData)
            exportData.append(try Data(contentsOf: fileURL))
            append("\n\n", to: &exportData)
        }

        try exportData.write(to: exportURL, options: .atomic)
        return exportURL
    }

    func configure() {
        lock.lock()
        defer { lock.unlock() }

        guard !didConfigure else {
            return
        }

        DDLog.add(DDOSLogger.sharedInstance)

        let fileLogger = DDFileLogger()
        fileLogger.rollingFrequency = 60 * 60 * 24
        fileLogger.logFileManager.maximumNumberOfLogFiles = 7
        DDLog.add(fileLogger)
        self.fileLogger = fileLogger

        didConfigure = true
        DDLogInfo("[logging] CocoaLumberJack configured")
    }

    private func append(_ string: String, to data: inout Data) {
        data.append(Data(string.utf8))
    }
}
