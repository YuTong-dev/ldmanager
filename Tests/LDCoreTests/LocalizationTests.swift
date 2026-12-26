import Foundation
import Testing
@testable import LDCore

@Suite struct Localization {
    @Test func defaultsToEnglishForCLIAndTests() {
        #expect(!CoreLocalization.isEnabled)
        #expect(JobStatus.idle.title == "Loaded, waiting")
        #expect(JobScope.user.title == "My Agents")
        #expect(Schedule.describe(interval: 1800) == "Every 30 minutes")
        #expect(ExitCode.short(78) == "Exit 78 · config error")
    }

    @Test func translatesCoreStringsToSimplifiedChinese() {
        CoreLocalization.with(enabled: true, locale: Locale(identifier: "zh-Hans")) {
            #expect(CoreLocalization.isNonEnglish)
            #expect(JobStatus.idle.title != "Loaded, waiting")
            #expect(JobScope.user.title != "My Agents")
            #expect(Schedule.describe(interval: 1800) != "Every 30 minutes")
            #expect(ExitCode.short(78) != "Exit 78 · config error")

            let missing = Job(
                definition: JobDefinition(
                    url: URL(fileURLWithPath: "/tmp/com.example.missing.plist"),
                    scope: .user,
                    raw: ["Label": "com.example.missing", "ProgramArguments": ["/nonexistent/tool"]]
                ),
                listing: nil,
                detail: nil,
                override: nil
            )
            let diag = Doctor.diagnose(missing)
            let finding = diag.findings.first { $0.id == "program" }
            #expect(finding != nil)
            #expect(finding?.key == "Its program is missing")
            #expect(finding?.headline != "Its program is missing")
        }
    }

    @Test func dismissalsSurviveLocaleSwitch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ldm-l10n-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("dismissed.json")

        let job = Job(
            definition: JobDefinition(
                url: URL(fileURLWithPath: "/tmp/com.example.missing.plist"),
                scope: .user,
                raw: ["Label": "com.example.missing", "ProgramArguments": ["/nonexistent/tool"]]
            ),
            listing: nil,
            detail: nil,
            override: nil
        )

        // Dismiss while running in Simplified Chinese
        try CoreLocalization.with(enabled: true, locale: Locale(identifier: "zh-Hans")) {
            let zhDiag = Doctor.diagnose(job)
            try Dismissals.dismiss(zhDiag, at: file)
        }

        // Still dismissed in English (CLI / switched system language)
        let saved = Dismissals.load(from: file)
        #expect(saved.first?.headline == "Its program is missing")
        let enDiag = Doctor.diagnose(job)
        #expect(enDiag.dismissedAt(saved) != nil)

        // Still dismissed back in Simplified Chinese
        CoreLocalization.with(enabled: true, locale: Locale(identifier: "zh-Hans")) {
            let zhDiag = Doctor.diagnose(job)
            #expect(zhDiag.dismissedAt(saved) != nil)
        }
    }
}
