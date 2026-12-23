import CryptoKit
import Foundation
import XCTest

@testable import Push

/// RFC 8291 as a computer encrypts (the sender's side, for the tests only): a fresh key, one record, 0x02 then padding
func webPushEncrypt(_ plain: Data, for keys: PushKeys, pad: Int = 0) throws -> Data {
    let me = try P256.KeyAgreement.PrivateKey(rawRepresentation: keys.privateKey).publicKey.x963Representation
    let sender = P256.KeyAgreement.PrivateKey()
    let shared = try sender.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: me))
    let senderKey = sender.publicKey.x963Representation
    let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    let ikm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: shared.withUnsafeBytes { Data($0) }),
                                     salt: keys.auth, info: Data("WebPush: info\0".utf8) + me + senderKey,
                                     outputByteCount: 32)
    let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                     info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16)
    let nonce = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                       info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12)
    let box = try AES.GCM.seal(plain + Data([2]) + Data(count: pad), using: cek,
                               nonce: AES.GCM.Nonce(data: nonce.withUnsafeBytes { Data($0) }))
    return salt + Data([0, 0, 16, 0]) + Data([65]) + senderKey + box.ciphertext + box.tag
}

final class PushCryptoTests: XCTestCase {
    /// Ferry's vector, made by its Linux server's own encrypt() (tools/push-vector.py there): another implementation
    func testFerrysVectorDecrypts() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "push-vector", withExtension: "json", subdirectory: "Fixtures"))
        let v = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: String]
        let keys = PushKeys(privateKey: Data(base64URL: v["privateKey"]!)!, auth: Data(base64URL: v["auth"]!)!)
        XCTAssertEqual(keys.p256dh, v["p256dh"])
        let plain = try PushCrypto.decrypt(Data(base64URL: v["body"]!)!, with: keys)
        XCTAssertEqual(String(decoding: plain, as: UTF8.self), v["plaintext"])
    }

    func testPaddingAndOtherKeys() throws {
        let keys = PushKeys.generate()
        let body = try webPushEncrypt(Data("hello".utf8), for: keys, pad: 7)
        XCTAssertEqual(try PushCrypto.decrypt(body, with: keys), Data("hello".utf8))
        XCTAssertThrowsError(try PushCrypto.decrypt(body, with: .generate()))
        XCTAssertThrowsError(try PushCrypto.decrypt(Data(count: 40), with: keys))
    }
}

final class PushMessageTests: XCTestCase {
    let keys = PushKeys.generate()

    func info(_ json: String, address: String = "abc123") throws -> [AnyHashable: Any] {
        ["a": address, "m": try webPushEncrypt(Data(json.utf8), for: keys).base64EncodedString(),
         "aps": ["mutable-content": 1]]
    }

    func testTheContractsPayloadOpens() throws {
        let n = try XCTUnwrap(PushNotice.open(try info(#"{"title":"Release notes","body":"Which picture?","app":"tasks","task":4360}"#),
                                              keys: keys))
        XCTAssertEqual(n.address, "abc123")
        XCTAssertEqual(n.message, PushMessage(title: "Release notes", body: "Which picture?", app: "tasks", task: 4360))
        XCTAssertEqual(n.info["task"] as? Int, 4360)
        XCTAssertNil(n.info["open"])
    }

    func testLenientFields() throws {
        let m = try JSONDecoder().decode(PushMessage.self, from: Data(##"{"title":"T","task":"#12","open":""}"##.utf8))
        XCTAssertEqual(m, PushMessage(title: "T", body: "", task: 12))
        let s = try JSONDecoder().decode(PushMessage.self, from: Data(#"{"title":"T","body":"B","app":"claude","open":"s-1"}"#.utf8))
        XCTAssertEqual(s.open, "s-1")
    }

    func testWhatDoesntOpenIsNil() throws {
        XCTAssertNil(PushNotice.open(try info(#"{"body":"no title"}"#), keys: keys))
        XCTAssertNil(PushNotice.open(try info("{}"), keys: .generate()))
        XCTAssertNil(PushNotice.open(["a": "x", "m": "not base64!"], keys: keys))
        XCTAssertNil(PushNotice.open(["m": "AAAA"], keys: keys))
    }

    func testTheTapsTarget() throws {
        // What the extension left
        let left = PushTarget(userInfo: ["notice": ["address": "a1", "task": 7]], keys: { nil })
        XCTAssertEqual(left, PushTarget(address: "a1", task: 7, session: nil))
        XCTAssertEqual(left?.script,
                       "dispatchEvent(new CustomEvent('nightdrive:open-task', { detail: { number: 7 }, cancelable: true }))")
        // The extension didn't run: opened here
        let raw = PushTarget(userInfo: try info(#"{"title":"T","body":"B","task":7,"open":"it's \"x\""}"#), keys: { self.keys })
        XCTAssertEqual(raw?.session, #"it's "x""#)
        XCTAssertEqual(raw?.script,
                       #"dispatchEvent(new CustomEvent('nightdrive:open-session', { detail: { id: "it's \"x\"" }, cancelable: true }))"#)
        // A `notice` somebody else put in the push says nothing
        let forged: [AnyHashable: Any] = ["notice": ["address": "a1", "task": 9, "remind": "r1"]]
        XCTAssertNil(PushTarget(userInfo: forged, keys: { self.keys }))
        let both = try info(#"{"title":"T","body":"B","task":7}"#).merging(forged) { $1 }
        XCTAssertEqual(PushTarget(userInfo: both, keys: { self.keys })?.task, 7)
        XCTAssertNil(PushTarget(address: "a", task: nil, session: nil).script)
        XCTAssertNil(PushTarget(userInfo: ["aps": [:]], keys: { self.keys }))
    }
}
