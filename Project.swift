import ProjectDescription

// The settings of an installation come from the environment: `.env` (ignored by git, a copy of `.env.example`,
// loaded by mise), repository variables in CI, workflow variables in Xcode Cloud. Nothing specific to someone's
// setup (team, bundle id) is written in this file.

/// Bundle identifier of the app (`TUIST_BUNDLE_ID_PREFIX`), also the prefix of the widget's and the tests'.
/// Required: it decides which app this build is on a device, and which app the sidecar's pushes reach.
let bundleIdPrefix: String = {
    guard case let .string(value) = Environment.bundleIdPrefix, !value.isEmpty else {
        fatalError(
            """
            TUIST_BUNDLE_ID_PREFIX is not set. Copy .env.example to .env, fill it in, and run `mise run generate` \
            (in CI: a repository variable; in Xcode Cloud: a workflow environment variable).
            """
        )
    }
    return value
}()
let deploymentTargets: DeploymentTargets = .multiplatform(iOS: "27.0", macOS: "27.0")

/// Apple Developer team used for automatic code signing (`TUIST_DEVELOPMENT_TEAM`). Optional: simulator builds
/// and the ad hoc signed CI builds need none; a device build without one fails at signing.
let developmentTeam: String? = if case let .string(value) = Environment.developmentTeam, !value.isEmpty {
    value
} else {
    nil
}

/// Code signing: automatic, with the team when there is one.
let signingSettings: SettingsDictionary = developmentTeam.map { SettingsDictionary().automaticCodeSigning(devTeam: $0) }
    ?? ["CODE_SIGN_STYLE": "Automatic"]

/// Push notifications (`TUIST_PUSH_NOTIFICATIONS=1`). Off by default: the push entitlement needs an App ID with
/// the Push Notifications capability and a provisioning profile, which builds signed ad hoc without a team (the
/// macOS CI builds) cannot have. When on, the app target gets the `aps-environment` entitlement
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
            // unique value per run, see .github/workflows/preview-*.yml.
            "CURRENT_PROJECT_VERSION": "1",
            // macOS: sandboxed app that only needs outgoing connections to the
            // Hermes instance. Ignored by the iOS SDK.
            "ENABLE_APP_SANDBOX": "YES",
            "ENABLE_OUTGOING_NETWORK_CONNECTIONS": "YES",
            // macOS: the microphone, for dictation. Ignored by the iOS SDK.
            "ENABLE_RESOURCE_ACCESS_AUDIO_INPUT": "YES",
            "ENABLE_HARDENED_RUNTIME": "YES",
        ].merging(signingSettings) { _, signing in signing }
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
