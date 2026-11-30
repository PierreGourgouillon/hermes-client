import ProjectDescription

/// Bundle identifier of the app. Override it with `TUIST_BUNDLE_ID_PREFIX`
/// (e.g. in an untracked `mise.local.toml`) to sign with another team.
let bundleIdPrefix: String = if case let .string(value) = Environment.bundleIdPrefix, !value.isEmpty {
    value
} else {
    "dev.mtmcapital.hermes"
}
let deploymentTargets: DeploymentTargets = .multiplatform(iOS: "27.0", macOS: "27.0")

/// Apple Developer team used for automatic code signing. Override it with
/// `TUIST_DEVELOPMENT_TEAM` (e.g. in an untracked `mise.local.toml`).
let developmentTeam: String = if case let .string(value) = Environment.developmentTeam, !value.isEmpty {
    value
} else {
    "S4J5D3N22R"
}

/// Push notifications (`TUIST_PUSH_NOTIFICATIONS=1`, e.g. in an untracked `mise.local.toml`). Off by default:
/// the push entitlement needs an App ID with the Push Notifications capability, which the default team's App ID
/// and the ad hoc signed CI builds do not have. When on, the app target gets the `aps-environment` entitlement
/// (`development` in Debug, `production` in Release) and the Info.plist key `HermesAPSEnvironment`, which shows
/// the Notifications setting.
let pushNotifications = Environment.pushNotifications.getBoolean(default: false)

/// Info.plist keys added for push notifications only.
let pushInfoPlist: [String: Plist.Value] = pushNotifications
    ? ["HermesAPSEnvironment": "$(APS_ENVIRONMENT)"]
    : [:]

/// App target settings for push notifications. iOS and macOS use different entitlement keys, and mixing them in
/// one file can break signing, so each SDK gets its own file.
let pushSettings: Settings? = pushNotifications
    ? .settings(
        base: [
            "CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]": "App/Hermes-iOS.entitlements",
            "CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]": "App/Hermes-iOS.entitlements",
            "CODE_SIGN_ENTITLEMENTS[sdk=macosx*]": "App/Hermes-macOS.entitlements",
        ],
        // A build run from Xcode gets sandbox tokens, an exported Release archive production ones.
        debug: ["APS_ENVIRONMENT": "development"],
        release: ["APS_ENVIRONMENT": "production"]
    )
    : nil

let project = Project(
    name: "Hermes",
    options: .options(
        automaticSchemesOptions: .disabled,
        disableBundleAccessors: true,
        disableSynthesizedResourceAccessors: true
    ),
    packages: [
        .local(path: "HermesKit"),
        .local(path: "HermesSpeech"),
    ],
    settings: .settings(
        base: [
            "SWIFT_VERSION": "6.0",
            "SWIFT_STRICT_CONCURRENCY": "complete",
            "SWIFT_UPCOMING_FEATURE_NONISOLATED_NONSENDING_BY_DEFAULT": "YES",
            "SWIFT_UPCOMING_FEATURE_INFER_ISOLATED_CONFORMANCES": "YES",
            "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
            // Build number (CFBundleVersion). CI previews override it with a
            // unique value per run, see .github/workflows/preview.yml.
            "CURRENT_PROJECT_VERSION": "1",
            // macOS: sandboxed app that only needs outgoing connections to the
            // Hermes instance. Ignored by the iOS SDK.
            "ENABLE_APP_SANDBOX": "YES",
            "ENABLE_OUTGOING_NETWORK_CONNECTIONS": "YES",
            // macOS: the microphone, for dictation. Ignored by the iOS SDK.
            "ENABLE_RESOURCE_ACCESS_AUDIO_INPUT": "YES",
            "ENABLE_HARDENED_RUNTIME": "YES",
        ].automaticCodeSigning(devTeam: developmentTeam)
    ),
    targets: [
        .target(
            name: "Hermes",
            destinations: [.iPhone, .iPad, .mac],
            product: .app,
            bundleId: bundleIdPrefix,
            deploymentTargets: deploymentTargets,
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Hermes",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "UILaunchScreen": [:],
                // Required by App Store Connect for Mac apps (ITMS-90242).
                "LSApplicationCategoryType": "public.app-category.productivity",
                // Export compliance: only the system's encryption (HTTPS, Keychain), which is exempt.
                "ITSAppUsesNonExemptEncryption": false,
                "NSCameraUsageDescription": "Take a photo to send in a message.",
                "NSMicrophoneUsageDescription":
                    "Dictate messages to Hermes. Speech is transcribed on your device and never leaves it.",
                // Only the old SFSpeechRecognizer asks for it, but it costs nothing and avoids a crash if a
                // prompt ever appears.
                "NSSpeechRecognitionUsageDescription":
                    "Dictate messages to Hermes. Speech is transcribed on your device and never leaves it.",
                // `hermes://` links, opened by the widget (`AppLink` in HermesChat).
                "CFBundleURLTypes": [
                    [
                        "CFBundleURLName": "\(bundleIdPrefix)",
                        "CFBundleURLSchemes": ["hermes"],
                    ],
                ],
            ].merging(pushInfoPlist) { _, push in push }),
            sources: ["App/Sources/**"],
            resources: ["App/Resources/**"],
            dependencies: [
                .package(product: "HermesAPI"),
                .package(product: "HermesSecurity"),
                .package(product: "HermesChat"),
                .package(product: "HermesVoice"),
                .package(product: "HermesSpeech"),
                .target(name: "HermesWidget"),
            ],
            settings: pushSettings
        ),
        .target(
            name: "HermesWidget",
            destinations: [.iPhone, .iPad, .mac],
            product: .appExtension,
            bundleId: "\(bundleIdPrefix).widget",
            deploymentTargets: deploymentTargets,
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Hermes",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.widgetkit-extension",
                ],
            ]),
            sources: ["Widget/Sources/**"],
            resources: ["Widget/Resources/**"],
            dependencies: [
                .package(product: "HermesChat"),
            ]
        ),
        .target(
            name: "HermesTests",
            destinations: [.iPhone, .iPad, .mac],
            product: .unitTests,
            bundleId: "\(bundleIdPrefix).tests",
            deploymentTargets: deploymentTargets,
            infoPlist: .default,
            sources: ["App/Tests/**"],
            dependencies: [
                .target(name: "Hermes")
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "Hermes",
            shared: true,
            buildAction: .buildAction(targets: ["Hermes"]),
            testAction: .targets(["HermesTests"]),
            runAction: .runAction(executable: "Hermes")
        )
    ]
)
