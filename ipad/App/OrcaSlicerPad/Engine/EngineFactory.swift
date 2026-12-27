import Foundation
import Security

/// Chooses the engine: the real core when built with ORCA_CORE=1 (OrcaCore.xcframework linked),
/// otherwise the Swift mocks.
@MainActor
enum EngineFactory {
    static private(set) var startupError: EngineError?

    static func makeEngine(drive: DriveFolder) -> Engine {
        #if DEBUG
        // Scripted flows: the test app's own Orca Cloud token goes first, so the core's startup
        // can't refresh a stale one against the real auth host (Simulator Keychain items survive
        // an uninstall). Only this app's item, by its service name.
        if ScriptedFlow.isRequested {
            SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: "OrcaSlicer/Auth"] as CFDictionary)
        }
        #endif
        #if ORCA_CORE
        if let res = Bundle.main.url(forResource: "OrcaCoreResources", withExtension: nil) {
            do {
                let core = try OCCore.engine(withResources: res.path, data: drive.dataDir.path, language: "en")
                return Engine(core: core, isMock: false)
            } catch {
                startupError = EngineError(error, command: "OCCore.engineWithResources")
            }
        } else {
            startupError = EngineError(kind: "Internal error", message: "OrcaCoreResources is missing from the app bundle.")
        }
        log("OrcaCore failed to start; falling back to the mock engine")
        #endif
        return Engine(core: MockEngine(dataDir: drive.dataDir), isMock: true)
    }

    static func makeViewport(for engine: Engine) -> any OCViewport {
        #if ORCA_CORE
        if !engine.isMock { return OCCore.viewport(for: engine.core) }
        #endif
        return MockViewport()
    }
}
