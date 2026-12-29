import XCTest
@testable import PairxChatCore

/// `ice_servers` of `call_join` (Cloudflare TURN for one join).
final class CallRelayTests: XCTestCase {
    func testAJoinCarriesItsRelays() throws {
        let json = #"{"url":"wss://api.zeyt.org/livekit","token":"t","identity":"1:s","ice_servers":[{"urls":["turns:turn.cloudflare.com:443?transport=tcp"],"username":"u","credential":"c"}]}"#
        let join = try JSONDecoder().decode(CallJoin.self, from: Data(json.utf8))
        XCTAssertEqual(join.ice_servers, [CallRelay(urls: ["turns:turn.cloudflare.com:443?transport=tcp"], username: "u", credential: "c")])
    }

    func testAJoinWithoutRelaysIsAsBefore() throws {
        let join = try JSONDecoder().decode(CallJoin.self, from: Data(#"{"url":"u","token":"t","identity":"i"}"#.utf8))
        XCTAssertNil(join.ice_servers)
        XCTAssertEqual(join, CallJoin(url: "u", token: "t", identity: "i"))
    }

    /// Through the binary protocol: the field of calls.proto comes back under its JSON name.
    func testRelaysSurviveTheBinaryWire() throws {
        var result = Pairx_Chat_V1_CallJoinResult()
        result.url = "u"; result.token = "t"; result.identity = "i"
        var relay = Pairx_Chat_V1_IceServer()
        relay.urls = ["turns:turn.cloudflare.com:443?transport=tcp"]; relay.username = "u"; relay.credential = "c"
        result.iceServers = [relay]
        var frame = Pairx_Chat_V1_ServerFrame()
        frame.response.id = 7
        frame.response.callJoin = result
        guard case .response(_, true, let data?, _, _, _) = try ChatWire.serverFrame(fromBinary: try frame.serializedData()) else {
            return XCTFail("not a response")
        }
        let join = try JSONDecoder().decode(CallJoin.self, from: data)
        XCTAssertEqual(join.ice_servers?.first?.username, "u")
    }
}
