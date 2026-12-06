# mysync on Apple devices

`MysyncCore/` is a Swift package holding the mysync core: the same Rust code
the web app runs, with a Swift interface generated from `native/src/lib.rs`.
Everything that must be the same on every device (encryption, sync, conflicts,
searches, the bin, tables, what to ask the server) is in there. An app adds
three things: the screens, somewhere to store the records the core hands it,
and the few lines in `Transport.swift` that carry a request to the server.

## Building the package

On a Mac with Xcode and [Rust](https://rustup.rs):

```sh
sh scripts/build-apple.sh        # iPhone, simulator and Mac; a few minutes the first time
sh scripts/build-apple.sh mac    # this Mac only: enough for the tests
```

This writes `MysyncCore/MysyncCoreFFI.xcframework` and
`MysyncCore/Sources/MysyncCore/Generated.swift`. Neither is in the repository;
run the script again after pulling changes to `core/` or `native/`.

## Testing it

```sh
cd apple/MysyncCore && swift test
```

One test runs a whole account against a real server. Start one that takes new
accounts and point the test at it:

```sh
MYSYNC_LISTEN=127.0.0.1:3199 MYSYNC_DATA=/tmp/mysync-test.sqlite MYSYNC_REGISTRATION=open cargo run -p mysync-server &
MYSYNC_TEST_SERVER=http://127.0.0.1:3199 swift test
```

## The iOS app

`Mysync/` is the app: SwiftUI, iOS 16 or later. Its project file is written by
hand (no generator): it names the `Sources/` folder, so a new Swift file needs
no change to it. Build the package first, then open
`Mysync/Mysync.xcodeproj` and run it on a simulator, or:

```sh
xcodebuild build -project apple/Mysync/Mysync.xcodeproj -scheme Mysync \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

That unsigned build is what CI makes; it compiles everything but cannot
use the Keychain, so signing in fails with error -34018. To run the app, let
Xcode sign it (the default when you press Run), or leave out
`CODE_SIGNING_ALLOWED=NO`.

The app keeps the session in the Keychain and the encrypted records in one
SQLite file per account, under Application Support.

## Using it in an app

In Xcode: File → Add Package Dependencies → Add Local… → `apple/MysyncCore`,
then `import MysyncCore`. `Tests/MysyncCoreTests` shows signing in, storing,
syncing and searching from start to end.

Stretching a password (`registerRequest`, `SignIn.loginRequest`,
`Session.passwordRequest`) takes a second or two: call those off the main
thread.
