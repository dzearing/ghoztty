// macos/Tests/Ghostty/SkillComponentTests.swift
import Foundation
import Testing
@testable import Ghostty

struct SkillComponentTests {
    private func tempHome() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func rollsBackOnPartialFailure() throws {
        let home = try tempHome()
        let files = try GhosttyAssets.skillFiles("ghoztty").map(\.path)
        let first = try #require(files.first), last = try #require(files.last)
        #expect(first != last, "the skill ships more than one file, so a write can fail part-way")
        // Force the LAST file's write to fail by placing a directory where it should go.
        let dir = home.appendingPathComponent(".copilot/skills/ghoztty")
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent(last), withIntermediateDirectories: true)
        let c = SkillComponent(agent: .copilot, homeDirectoryURL: home, fileManager: .default)
        #expect(throws: (any Error).self) { try c.install() }
        // The files written before it must have been rolled back — no partial install left behind.
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(first).path))
    }

    @Test func mixedStateReportsOutdated() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .copilot, homeDirectoryURL: home, fileManager: .default)
        try c.install()
        try FileManager.default.removeItem(at: home.appendingPathComponent(".copilot/skills/ghoztty/SKILL.md"))
        #expect(c.state() == .outdated)
    }

    @Test func installsIdempotentlyAndDetectsDrift() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .copilot, homeDirectoryURL: home, fileManager: .default)
        #expect(c.state() == .notInstalled)
        try c.install()
        #expect(c.state() == .installed)
        let ghz = home.appendingPathComponent(".copilot/skills/ghoztty/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: ghz.path))
        for retired in SkillComponent.retiredSkillNames {
            #expect(!FileManager.default.fileExists(
                atPath: home.appendingPathComponent(".copilot/skills/\(retired)").path),
                "a retired skill (\(retired)) is not installed")
        }
        try c.install() // idempotent
        #expect(c.state() == .installed)
        try "tampered <!-- ghoztty-managed -->".write(to: ghz, atomically: true, encoding: .utf8)
        #expect(c.state() == .outdated)
        try c.uninstall()
        #expect(c.state() == .notInstalled)
    }

    /// A skill is its directory: the reference files `SKILL.md` points the
    /// agent at are installed beside it, each with the marker, and go with it.
    @Test func installsEveryFileOfASkill() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .claude, homeDirectoryURL: home, fileManager: .default)
        try c.install()
        let dir = home.appendingPathComponent(".claude/skills/ghoztty")
        let bundled = try GhosttyAssets.skillFiles("ghoztty").map(\.path)
        #expect(bundled.count > 1, "the ghoztty skill ships reference files beside SKILL.md")
        for path in bundled {
            let text = try String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8)
            #expect(text.contains(SkillComponent.marker), "\(path) carries the managed marker")
        }
        try c.uninstall()
        #expect(!FileManager.default.fileExists(atPath: dir.path), "an emptied skill directory goes too")
    }

    /// A reference file an earlier version shipped and this one does not is
    /// stale: it reads as outdated and an update removes it. A file of the
    /// user's in the same directory is never touched.
    @Test func anUpdateRemovesManagedFilesTheBundleNoLongerShips() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .claude, homeDirectoryURL: home, fileManager: .default)
        try c.install()
        let dir = home.appendingPathComponent(".claude/skills/ghoztty")
        let stale = dir.appendingPathComponent("old-reference.md")
        let mine = dir.appendingPathComponent("my-notes.md")
        try "old\n\(SkillComponent.marker)\n".write(to: stale, atomically: true, encoding: .utf8)
        try "my own notes".write(to: mine, atomically: true, encoding: .utf8)
        #expect(c.state() == .outdated)

        try c.install()
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: mine.path))
        #expect(c.state() == .installed)

        try c.uninstall()
        #expect(FileManager.default.fileExists(atPath: mine.path), "the user's file survives uninstall")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("SKILL.md").path))
    }

    /// `process-feedback` was installed by earlier versions and is no longer
    /// shipped. A copy the app installed (it carries the marker) reads as an
    /// update and goes with it, directory and all — a stale skill would keep
    /// telling the agent to drain a feedback queue nothing writes any more.
    @Test func anUpdateRemovesARetiredSkillTheAppInstalled() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .claude, homeDirectoryURL: home, fileManager: .default)
        try c.install()
        let retired = home.appendingPathComponent(".claude/skills/process-feedback")
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        let skill = retired.appendingPathComponent("SKILL.md")
        try "old skill\n\(SkillComponent.marker)\n".write(to: skill, atomically: true, encoding: .utf8)
        #expect(c.state() == .outdated)

        try c.install()
        #expect(!FileManager.default.fileExists(atPath: skill.path))
        #expect(!FileManager.default.fileExists(atPath: retired.path), "the emptied directory goes too")
        #expect(c.state() == .installed)
    }

    /// A file of the user's in a retired skill's directory is theirs: it is
    /// never touched, keeps the directory, and does not read as an update.
    @Test func aRetiredSkillKeepsTheUsersOwnFiles() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .claude, homeDirectoryURL: home, fileManager: .default)
        let retired = home.appendingPathComponent(".claude/skills/process-feedback")
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        let managed = retired.appendingPathComponent("SKILL.md")
        let mine = retired.appendingPathComponent("my-notes.md")
        try "old skill\n\(SkillComponent.marker)\n".write(to: managed, atomically: true, encoding: .utf8)
        try "my own notes".write(to: mine, atomically: true, encoding: .utf8)

        try c.install()
        #expect(!FileManager.default.fileExists(atPath: managed.path))
        #expect(FileManager.default.fileExists(atPath: mine.path))
        #expect(c.state() == .installed)
    }

    /// Uninstall takes a retired skill's managed files with it too.
    @Test func uninstallRemovesARetiredSkillTheAppInstalled() throws {
        let home = try tempHome()
        let c = SkillComponent(agent: .claude, homeDirectoryURL: home, fileManager: .default)
        try c.install()
        let retired = home.appendingPathComponent(".claude/skills/process-feedback")
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        try "old skill\n\(SkillComponent.marker)\n".write(
            to: retired.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        try c.uninstall()
        #expect(!FileManager.default.fileExists(atPath: retired.path))
        #expect(c.state() == .notInstalled)
    }
}
