import Foundation
import IOKit
import IOKit.serial

/// Mac에 연결된 시리얼 포트 하나
struct SerialDevice: Identifiable, Hashable, Sendable {
    /// 예: `/dev/cu.usbserial-1410`
    let path: String
    /// USB 장치 이름 (USB가 아니면 nil)
    let productName: String?
    let vendorID: Int?
    let productID: Int?

    var id: String { path }
    var isUSB: Bool { vendorID != nil }

    var displayName: String {
        let short = Self.shortName(path)
        guard let productName, !productName.isEmpty else { return short }
        return "\(short) — \(productName)"
    }

    static func shortName(_ path: String) -> String {
        path.hasPrefix("/dev/") ? String(path.dropFirst(5)) : path
    }

    /// 연결된 포트 목록 (USB 장치가 먼저)
    static func available() -> [SerialDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var devices: [SerialDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = IORegistryEntryCreateCFProperty(
                service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String else { continue }
            devices.append(SerialDevice(
                path: path,
                productName: parentProperty(service, "USB Product Name") as? String,
                vendorID: parentProperty(service, "idVendor") as? Int,
                productID: parentProperty(service, "idProduct") as? Int
            ))
        }
        return devices.sorted {
            $0.isUSB != $1.isUSB ? $0.isUSB : $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    private static func parentProperty(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
    }
}
