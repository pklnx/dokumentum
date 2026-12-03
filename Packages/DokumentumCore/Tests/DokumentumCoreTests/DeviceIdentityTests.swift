import DokumentumCore
import DokumentumTestSupport
import Foundation
import Testing

/// This device's `processingDeviceID`: made once, then read back; per defaults suite.
struct DeviceIdentityTests {
    @Test func theIDIsMadeOnceAndKept() throws {
        let suite = TestDefaultsSuite(topic: "DeviceIdentity")
        let defaults = try #require(UserDefaults(suiteName: suite.name))
        defer { suite.remove() }

        let first = DeviceIdentity.processingDeviceID(in: defaults)
        #expect(UUID(uuidString: first) != nil)
        #expect(DeviceIdentity.processingDeviceID(in: defaults) == first)
        #expect(defaults.string(forKey: DeviceIdentity.defaultsKey) == first)
        #expect(
            DeviceIdentity.processingDeviceID(environment: ProcessingEnvironment(defaultsSuite: suite.name)) == first)
    }

    @Test func aValueThatIsNoUUIDIsReplaced() throws {
        let suite = TestDefaultsSuite(topic: "DeviceIdentity")
        let defaults = try #require(UserDefaults(suiteName: suite.name))
        defer { suite.remove() }
        defaults.set("", forKey: DeviceIdentity.defaultsKey)

        let id = DeviceIdentity.processingDeviceID(in: defaults)
        #expect(UUID(uuidString: id) != nil)
        #expect(defaults.string(forKey: DeviceIdentity.defaultsKey) == id)
    }
}
