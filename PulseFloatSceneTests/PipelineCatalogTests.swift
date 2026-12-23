@testable import PulseFloatScene
import XCTest

/// 背景預先編譯的清單有沒有跟上主題；漏掉的 pipeline 會在第一次切換主題時卡住主執行緒。
@MainActor
final class PipelineCatalogTests: XCTestCase {
    private static let hint = "重新產生：scripts/shots.sh --pipelines PulseFloatScene/GPU/PipelineCatalog.swift"

    func testCatalogListsEveryPipelineTheThemesBuild() throws {
        let context = try XCTUnwrap(PipelineSurvey.run(), "這台機器沒有 Metal 裝置")
        XCTAssertNil(context.lastError)
        let render = context.renderVariants, compute = context.computeNames
        let missing = render.subtracting(PipelineCatalog.render).map { "\($0.vertex)+\($0.fragment) \($0.format.rawValue)" }
            + compute.subtracting(PipelineCatalog.compute)
        XCTAssertTrue(missing.isEmpty, "PipelineCatalog 少了 \(missing.sorted())。\(Self.hint)")

        let prewarmed = Set(GPUThemeFactory.shaders.flatMap { context.library($0)?.functionNames ?? [] })
        let unreachable = Set(render.map(\.signature)).union(compute).subtracting(prewarmed)
        XCTAssertTrue(unreachable.isEmpty, "這些函式的 shader 沒有放進 GPUThemeFactory.shaders，不會預先編譯：\(unreachable.sorted())")
    }

    func testPrewarmFinishesWithEveryLibraryReady() async throws {
        let device = try XCTUnwrap(GPUContext.shared?.device, "這台機器沒有 Metal 裝置")
        let context = try XCTUnwrap(GPUContext(device: device))
        await context.prewarmFinished()
        context.prewarm(GPUThemeFactory.shaders)
        await context.prewarmFinished()
        XCTAssertTrue(GPUThemeFactory.shaders.allSatisfy(context.isCompiled))
        XCTAssertTrue(context.renderVariants.isEmpty, "只填滿磁碟快取，不留著所有主題的 pipeline")
    }
}
