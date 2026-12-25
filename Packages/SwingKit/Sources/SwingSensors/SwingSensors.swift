import SwingCore

public enum HardwareSensors {
    /// Every hardware source this platform supports.
    @MainActor public static func makeSources() -> [any MotionSource] { [] }
}
