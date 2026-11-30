// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

@objc protocol UbuntuiOSJITService {
    func enableJIT(pairingData: Data, reply: @escaping (String?) -> Void)
}

@objc protocol UbuntuiOSJITClient {
    func updateJITStatus(_ status: String)
    func debuggerDidAttach()
}
