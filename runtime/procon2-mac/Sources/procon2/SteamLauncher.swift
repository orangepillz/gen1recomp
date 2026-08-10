import Foundation

/// SDL game-controller mapping so Steam recognizes the enabled controller.
/// Button indices measured from hardware with `procon2 learn`:
/// b0=B b1=A b2=Y b3=X b4=R b5=ZR b6=+ b7=RStick b8-11=DPad(down,right,left,up)
/// b12=L b13=ZL b14=− b15=LStick b16=Home b17=Capture b18=GR b19=GL b20=C
/// The D-pad is plain buttons (the HID descriptor has no hat switch).
enum SteamLauncher {
    static let mappingBody =
        "Nintendo Switch 2 Pro Controller," +
        "a:b1,b:b0,x:b3,y:b2,back:b14,start:b6,guide:b16,misc1:b17," +
        "leftshoulder:b12,rightshoulder:b4,lefttrigger:b13,righttrigger:b5," +
        "leftstick:b15,rightstick:b7," +
        "dpup:b11,dpdown:b8,dpleft:b10,dpright:b9," +
        "leftx:a0,lefty:a1,rightx:a2,righty:a3," +
        "paddle1:b19,paddle2:b18,paddle3:b20," +
        "platform:Mac OS X,"

    /// Two GUID variants: SDL encodes the USB bcdDevice (0x0201) into the
    /// GUID on some versions and zeroes it on others.
    static let sdlMapping = [
        "030000007e0500006920000001000000,\(mappingBody)",
        "030000007e0500006920000001020000,\(mappingBody)",
    ].joined(separator: "\n")

    static let steamBinary = "/Applications/Steam.app/Contents/MacOS/steam_osx"

    static func launch() {
        guard FileManager.default.fileExists(atPath: steamBinary) else {
            fail("Steam not found at \(steamBinary). Install Steam first.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: steamBinary)
        var env = ProcessInfo.processInfo.environment
        env["SDL_GAMECONTROLLERCONFIG"] = sdlMapping
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            log("Steam launched with the ProCon 2 SDL mapping.")
        } catch {
            fail("Failed to launch Steam: \(error.localizedDescription)")
        }
    }
}
