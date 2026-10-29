import Clocks
import Foundation
import CryptoKit
import OpenConnectionUpdater

let usage = """
    make-appcast: sign OpenConnection update feeds (Ed25519)

      make-appcast keygen  --private-key FILE            create a key pair; prints the public key to pin
      make-appcast sign    --private-key FILE --items items.json --output appcast.json
                           items.json is an array; an item may give "archive": "path" instead of sha256/size
      make-appcast verify  --public-key BASE64 --feed appcast.json
      make-appcast hash    FILE                          print SHA-256 and size

    The private key file holds a base64 seed with mode 0600. Never commit it.
    """

func fail(_ m: String) -> Never {
    FileHandle.standardError.write(Data((m + "\n").utf8))
    exit(1)
}
func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func need(_ name: String, _ args: [String]) -> String {
    guard let v = option(name, in: args) else { fail("missing \(name)\n\n\(usage)") }
    return v
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail(usage) }
do {
    switch command {
    case "keygen":
        let key = Curve25519.Signing.PrivateKey()
        try FeedBuilder.writePrivateKey(key, to: URL(fileURLWithPath: need("--private-key", args)))
        print("public key (pin this in the app):\n\(key.publicKey.rawRepresentation.base64EncodedString())")
    case "sign":
        let key = try FeedBuilder.loadPrivateKey(at: URL(fileURLWithPath: need("--private-key", args)))
        let itemsURL = URL(fileURLWithPath: need("--items", args))
        let inputs = try JSONDecoder().decode([FeedBuilder.Input].self, from: Data(contentsOf: itemsURL))
        let cast = try FeedBuilder.build(inputs: inputs, relativeTo: itemsURL.deletingLastPathComponent(), generatedAt: SystemClock().now())
        let signed = try AppcastSigner.sign(cast, with: key)
        try AppcastSigner.encode(signed).write(to: URL(fileURLWithPath: need("--output", args)), options: .atomic)
        print("signed \(cast.items.count) item(s)")
    case "verify":
        let pinned = try PinnedKey(base64: need("--public-key", args))
        let cast = try AppcastVerifier.verify(Data(contentsOf: URL(fileURLWithPath: need("--feed", args))), pinned: pinned)
        print("valid: \(cast.items.count) item(s), generated \(cast.generatedAt)")
    case "hash":
        guard args.count == 2 else { fail(usage) }
        let r = try FeedBuilder.sha256Hex(of: URL(fileURLWithPath: args[1]))
        print("\(r.hex)  \(r.size)")
    default: fail(usage)
    }
} catch { fail("error: \(error)") }
