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

## The iOS apps

`Mysync/` holds four apps in one Xcode project: **Mysync**, the notes,
**Myvault**, the password vault, **Mytasks**, the tasks, and **Mycontacts**,
the contacts. All are SwiftUI,
iOS 16 or later. The project file is written by hand (no generator): it names
five folders, so a new Swift file needs no change to it.

- `Sources/` is the notes app, `Vault/` the vault, `Tasks/` the tasks,
  `Contacts/` the contacts.
- `Shared/` is in all four: the replica on this device and its sync
  (`SyncedModel`, under each app's own model), the sign-in screen, the account screen (password,
  two-step sign-in, signing out), the Keychain, the record store and the
  colours.

Build the package first, then open `Mysync/Mysync.xcodeproj`, choose the
scheme (Mysync, Myvault, Mytasks or Mycontacts) and run it on a simulator, or:

```sh
xcodebuild build -project apple/Mysync/Mysync.xcodeproj -scheme Myvault \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

That unsigned build is what CI makes; it compiles everything but cannot
use the Keychain, so signing in fails with error -34018. To run an app, let
Xcode sign it (the default when you press Run), or leave out
`CODE_SIGNING_ALLOWED=NO`.

Each app keeps the encrypted records in one SQLite file per account, under
its own Application Support, and syncs on its own. The session (token and
key) is one for all: it is in a Keychain group they share
(`Mysync.entitlements`), so signing in to one signs the others in, and signing
out of one signs the others out. The app that was signed out from afar keeps
its records on the device, unsent changes included; without the key nobody
can read them, and signing in again brings them back.

All the apps open the same account screen from their settings: changing the
password, two-step sign-in, signing out and signing the other devices out
are there and nowhere else. Each
app syncs once more when it leaves the screen.

The vault has a lock of its own: it opens with Face ID, Touch ID or the
device's passcode, and locks again when the app has been out of sight for a
minute. The lock is a door, not a second key: the key is in the Keychain
either way, because the notes app needs it without asking. A device with no
passcode cannot lock the vault. A password or code copied from a login
leaves the clipboard after a minute and is not handed to other devices.

The tasks app opens on what is due today. A tick can be taken back for a few
seconds, also for a task that repeats. It does not alert: what is due shows
when the app is opened.

### On your own iPhone, with a free Apple account

No paid developer account is needed. With a free one the app stops opening
after 7 days; running it again from Xcode renews it and keeps the notes.

1. `sh scripts/build-apple.sh`, once, and again when `core/` or `native/` change.
2. Xcode → Settings → Accounts → **+** → Apple Account: sign in with your
   Apple ID. This makes a free "Personal Team".
3. Open `apple/Mysync/Mysync.xcodeproj`. Click the blue **Mysync** project at
   the top of the left column → target **Mysync** → **Signing & Capabilities**.
   Leave "Automatically manage signing" ticked and choose your Personal Team.
   If Xcode says the bundle identifier is not available, change
   `xyz.matasci.mysync` to something of your own, such as
   `xyz.matasci.mysync.dev`. Do the same for the targets **Myvault** and
   **Mytasks**, with the same team: the apps share a sign-in only when one
   team signs them all.
4. Connect the iPhone by cable, unlock it and tap **Trust**.
5. On the iPhone: Settings → Privacy & Security → **Developer Mode** → on. It
   restarts. (The switch appears only after the phone has been connected to
   Xcode once.)
6. In Xcode choose the iPhone in the bar at the top and press **Run** (⌘R). The
   first build for a new phone takes a few minutes. To put another app on
   the phone, choose its scheme next to the iPhone in that bar and run again.
7. The first time, the iPhone refuses to open the app. Settings → General →
   **VPN & Device Management** → your Apple ID → **Trust**, then open it again.

Do not commit the team that step 3 writes into `project.pbxproj`
(`DEVELOPMENT_TEAM`); it is yours alone.

## Using it in an app

In Xcode: File → Add Package Dependencies → Add Local… → `apple/MysyncCore`,
then `import MysyncCore`. `Tests/MysyncCoreTests` shows signing in, storing,
syncing and searching from start to end.

Stretching a password (`registerRequest`, `SignIn.loginRequest`,
`Session.passwordRequest`) takes a second or two: call those off the main
thread.
