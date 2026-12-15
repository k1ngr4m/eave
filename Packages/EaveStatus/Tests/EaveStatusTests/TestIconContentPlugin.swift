import Foundation
@testable import EaveStatus

struct TestIconContentPlugin: IconContentPlugin {
    let descriptor: IconContentPluginDescriptor
    var result: SourceResult<IconContentPayload> = .unavailable(.unavailable)

    func resolve(presentationID: String, context: IconContentContext) -> SourceResult<IconContentPayload> {
        result
    }
}
