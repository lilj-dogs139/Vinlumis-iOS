import Foundation
var checks = 0
func check(_ value: Bool) { precondition(value); checks += 1 }
func rejected(_ body: () throws -> Void) { do {try body(); fatalError("accepted invalid proof")} catch {checks += 1} }
let nonce = "000102030405060708090a0b0c0d0e0f"
let challenge = DeviceRegistrationChallenge(challengeID:"reg_"+nonce, nonce:nonce, expiresAt:Date().timeIntervalSince1970+120)
let command = try challenge.command()
check(command == Data([1]+Array(UInt8(0)...15)))
let identity = DeviceIdentity(number:4, hardwareID:"010203040506")
let response = command + Data([4,1,2,3,4,5,6]) + Data(repeating:0xaa,count:32)
let proof = try DeviceRegistrationProof(response, challenge:challenge, identity:identity)
check(proof.deviceID == "i53_010203040506" && proof.number == 4 && proof.signature == String(repeating:"aa",count:32))
for index in 0..<24 {
    var wrong = response; wrong[index] ^= 1
    rejected { _ = try DeviceRegistrationProof(wrong, challenge:challenge, identity:identity) }
}
for count in [0,16,17,24,55,57,100] {
    rejected { _ = try DeviceRegistrationProof(Data(repeating:1,count:count), challenge:challenge, identity:identity) }
}
rejected { _ = try DeviceRegistrationProof(response, challenge:challenge, identity:DeviceIdentity(number:4,hardwareID:"ABCDEF040506")) }
rejected { _ = try DeviceRegistrationChallenge(challengeID:"reg_"+nonce,nonce:nonce,expiresAt:1).command() }
rejected { _ = try DeviceRegistrationChallenge(challengeID:"reg_wrong",nonce:nonce,expiresAt:Date().timeIntervalSince1970+120).command() }
let encoded = try JSONEncoder().encode(proof)
check(!String(decoding:encoded,as:UTF8.self).contains("secret"))
let now = Date()
func automatic(_ connected: Bool = true, _ proof: Bool = true, _ account: Bool = true,
               _ registered: Bool = false, _ pending: Bool = false, _ retry: Date? = nil) -> Bool {
    AutomaticRegistrationPolicy.canAttempt(connected: connected, supportsProof: proof,
        authenticated: account, registered: registered, inFlight: pending, retryAfter: retry, now: now)
}
check(automatic())
check(automatic(false) == false)
check(automatic(true, false) == false)
check(automatic(true, true, false) == false)
check(automatic(true, true, true, true) == false) // Preserve a registered device's chart opt-out.
check(automatic(true, true, true, false, true) == false)
check(automatic(true, true, true, false, false, now.addingTimeInterval(30)) == false)
check(automatic(true, true, true, false, false, now.addingTimeInterval(-1)))
print("\(checks) registration protocol checks passed (synthetic)")
