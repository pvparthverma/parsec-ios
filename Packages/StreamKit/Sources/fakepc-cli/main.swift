import FakePC
import Foundation
import StreamKit

// Run with `swift run fakepc-cli`, then launch a debug build of the app with:
//   ARCSECOND_API_URL=http://127.0.0.1:8901  ARCSECOND_SIGNALING_URL=ws://127.0.0.1:8902
// Add --sound for a test tone.

setvbuf(stdout, nil, _IOLBF, 0)
let api = try FakeAPI(port: 8901)
api.start()
let pc = try FakePC(port: 8902, size: CGSize(width: 1920, height: 1080), playsSound: CommandLine.arguments.contains("--sound"))
pc.onMessage = { message in
    if message.kind != .mouseMotion { print(message.kind.map { "\($0)" } ?? "opcode \(message.opcode)", message.a, message.b, message.c) }
}
Task {
    let url = await pc.start()
    print("Fake PC ready. API http://127.0.0.1:8901, signalling \(url.absoluteString)")
    print("Sign in with any email and the password “\(FakeAPI.password)”. An email containing “2fa” also asks for \(FakeAPI.twoFactorCode).")
}
dispatchMain()
