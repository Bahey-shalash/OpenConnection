import Foundation
import EndpointSecurity
import Testing

@testable import EndpointSecurityPlatform

struct ESProcessLifecycleSourceTests {
    @Test("the client subscribes to exec and exit and nothing else")
    func subscribesToExecAndExit() {
        #expect(ESProcessLifecycleSource.subscribedEvents == [ES_EVENT_TYPE_NOTIFY_EXEC, ES_EVENT_TYPE_NOTIFY_EXIT])
    }

    @Test("a client creation result maps to its typed error")
    func clientCreationResultMapsToATypedError() {
        #expect(ESProcessLifecycleSource.error(for: ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED) == .notEntitled)
        #expect(ESProcessLifecycleSource.error(for: ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED) == .notPermitted)
        #expect(ESProcessLifecycleSource.error(for: ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS) == .tooManyClients)
    }
}
