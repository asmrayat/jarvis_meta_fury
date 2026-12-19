// Jarvis - SigningInfo.swift
// The Apple Team ID this installed copy was signed with.
//
// Meta's glasses SDK needs the Apple Team ID in two places: the app's Info.plist (MWDAT → TeamID,
// filled from DEVELOPMENT_TEAM at build time) and the Wearables Developer Center project. Without
// Xcode (e.g. built on GitHub Actions and installed with Sideloadly using a free Apple ID) there's
// no easy way to see a free "Personal Team" ID — but the provisioning profile embedded in the
// installed app has it. Settings → Glasses shows it so the user can copy it.

import Foundation

enum SigningInfo {

    /// Team ID from the embedded provisioning profile (the team that actually signed this install),
    /// or nil (simulator, or a build that wasn't signed with a profile).
    static let signedTeamID: String? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              // Latin-1 maps every byte to a character, so the signed CMS wrapper can't fail decoding.
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              start.lowerBound < end.upperBound,
              let xml = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any],
              let teams = plist["TeamIdentifier"] as? [String],
              let team = teams.first, !team.isEmpty
        else { return nil }
        return team
    }()

    /// Team ID baked into Info.plist at build time (what the glasses SDK reads).
    static var builtTeamID: String? {
        guard let mwdat = Bundle.main.object(forInfoDictionaryKey: "MWDAT") as? [String: Any],
              let team = mwdat["TeamID"] as? String else { return nil }
        let trimmed = team.trimmingCharacters(in: .whitespaces)
        // An unset build setting can come through literally as "$(DEVELOPMENT_TEAM)".
        return trimmed.isEmpty || trimmed.contains("$") ? nil : trimmed
    }

    /// Built for Meta's Developer Mode (no Meta App ID): Meta skips app checks, so no Team ID is
    /// needed — Developer Mode just has to be on in the Meta AI app.
    static var isDeveloperModeBuild: Bool {
        guard let mwdat = Bundle.main.object(forInfoDictionaryKey: "MWDAT") as? [String: Any] else { return true }
        let appID = (mwdat["MetaAppID"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        return appID.isEmpty || appID == "0" || appID.contains("$")
    }

    /// True when a registered build's Team ID doesn't match the team that signed this install,
    /// which makes glasses camera sessions fail with "Device unavailable".
    static var teamIDMismatch: Bool {
        guard !isDeveloperModeBuild, let signed = signedTeamID else { return false }
        return builtTeamID != signed
    }
}
