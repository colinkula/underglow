// SPDX-License-Identifier: GPL-3.0-or-later

/// What `GET /v1/status` answers.
public struct Status: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var connection: String
        public var battery: Int?
        public var charging: Bool?
        public init(_ state: DeviceState) {
            switch state.connection {
            case .missing: connection = "not connected"
            case .needsPermission: connection = "needs permission"
            case .asleep: connection = "asleep"
            case .ready: connection = "connected"
            }
            guard state.connection != .missing else { return }
            battery = state.battery?.percent
            charging = state.battery?.isCharging
        }
    }
    public var keyboard: Device
    public var mouse: Device
    /// Whose lights are showing: "you", or a program's name.
    public var lights: String
    public init(keyboard: Device, mouse: Device, lights: String) { (self.keyboard, self.mouse, self.lights) = (keyboard, mouse, lights) }
}
