import XCTest
@testable import TokenMeter

final class SourceCatalogTests: XCTestCase {
    func testEverySourceAndProviderHasOneDeclarationInEstablishedOrder() {
        XCTAssertEqual(SourceCatalog.entries.map(\.source), HistorySource.allCases)
        XCTAssertEqual(SourceCatalog.entries.map(\.provider), Provider.allCases)
        XCTAssertEqual(Set(SourceCatalog.entries.map(\.source)).count, HistorySource.allCases.count)
        XCTAssertEqual(Set(SourceCatalog.entries.map(\.provider)).count, Provider.allCases.count)
        for descriptor in SourceCatalog.entries {
            XCTAssertEqual(SourceCatalog.provider(for: descriptor.source), descriptor.provider)
            XCTAssertEqual(SourceCatalog.source(for: descriptor.provider), descriptor.source)
        }
    }

    func testMetadataRegistryIsDerivedFromLocalCapabilitiesNotASecondSourceList() {
        XCTAssertEqual(LocalUsageCollectorRegistry.collectors.map(\.source), SourceCatalog.localSources)
        XCTAssertFalse(SourceCatalog.localSources.contains(.cursor))
        XCTAssertFalse(SourceCatalog.localSources.contains(.deepseek))
        XCTAssertEqual(SourceCatalog.codingAgentSources, HistorySource.codingAgents)
        for source in HistorySource.allCases {
            XCTAssertEqual(LocalUsageCollectorRegistry.displayName(for: source), SourceCatalog.descriptor(for: source).displayName)
            XCTAssertEqual(SourceHealth.roots(for: source), SourceCatalog.descriptor(for: source).roots())
        }
    }

    func testCapabilitiesDoNotInventUnavailableModelOrSkillMetrics() {
        XCTAssertFalse(SourceCatalog.descriptor(for: .cursor).capabilities.contains(.modelDetail))
        XCTAssertFalse(SourceCatalog.descriptor(for: .cursor).capabilities.contains(.hourlyUsage))
        XCTAssertFalse(SourceCatalog.descriptor(for: .qwen).capabilities.contains(.skills))
        XCTAssertTrue(SourceCatalog.descriptor(for: .copilot).capabilities.contains(.skills))
        XCTAssertFalse(SourceCatalog.descriptor(for: .copilot).capabilities.contains(.hourlyUsage))
        XCTAssertFalse(SourceCatalog.descriptor(for: .copilot).capabilities.contains(.recentActivity))
        XCTAssertFalse(SourceCatalog.descriptor(for: .qwen).capabilities.contains(.recentActivity))
        XCTAssertFalse(SourceCatalog.descriptor(for: .cursor).capabilities.contains(.recentActivity))
        XCTAssertFalse(SourceCatalog.descriptor(for: .deepseek).capabilities.contains(.recentActivity))
        for source in [HistorySource.claude, .codex, .kimi, .opencode, .gemini, .antigravity] {
            XCTAssertTrue(SourceCatalog.descriptor(for: source).capabilities.contains(.recentActivity), source.rawValue)
            XCTAssertTrue(SourceCatalog.descriptor(for: source).capabilities.contains(.hourlyUsage), source.rawValue)
        }
        // 上游供应商字段仅 OpenCode SQLite 显式记录，其余来源不声明该能力
        XCTAssertEqual(
            SourceCatalog.entries.filter { $0.capabilities.contains(.upstreamProvider) }.map(\.source),
            [.opencode]
        )
        XCTAssertEqual(SourceCatalog.descriptor(for: .kimi).historyAuthority, .replaceConfirmedEmpty)
        XCTAssertEqual(SourceCatalog.descriptor(for: .codex).historyAuthority, .retainAbsent)
    }
}
