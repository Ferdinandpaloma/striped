import SwingCore

public enum HardwareSensors {
    /// Every hardware source this platform supports. Call once: the sources own system-wide delegates.
    @MainActor public static func makeSources() -> [any MotionSource] {
        #if os(iOS)
        [
            WatchMotionSource(),
            PhoneMotionSource(),
            HeadphoneMotionSource(),
            BluetoothIMUSource(arm: .externalLeadArm),
            BluetoothIMUSource(arm: .externalTrailArm),
        ]
        #else
        []
        #endif
    }
}
