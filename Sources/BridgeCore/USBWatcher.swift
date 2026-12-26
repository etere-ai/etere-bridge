// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import IOKit

/// Tells when any USB device comes or goes. Which one it was is for the
/// driver's list to say.
public enum USBWatcher {
    public static func changes() -> AsyncStream<Void> {
        // One pending notice is enough: whoever hears it looks at everything again.
        let (stream, sink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return stream }
        IONotificationPortSetDispatchQueue(port, DispatchQueue(label: "usb changes"))
        // Lives as long as the app: nobody ever stops looking.
        let context = Unmanaged.passRetained(Sink(sink)).toOpaque()
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var devices: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(port, event, IOServiceMatching("IOUSBHostDevice"), { context, devices in
                Self.drain(devices)
                if let context { Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue().continuation.yield() }
            }, context, &devices)
            // The notification is armed only once the first batch has been read.
            if status == KERN_SUCCESS { drain(devices) }
        }
        return stream
    }

    private final class Sink {
        let continuation: AsyncStream<Void>.Continuation
        init(_ continuation: AsyncStream<Void>.Continuation) { self.continuation = continuation }
    }

    private static func drain(_ devices: io_iterator_t) {
        while case let device = IOIteratorNext(devices), device != 0 { IOObjectRelease(device) }
    }
}
