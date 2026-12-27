# Git Reflector for macOS

A native macOS app for [git-reflector](https://github.com/MOZGIII/git-reflector), written in
SwiftUI. It talks to a running reflector through its control API, on the control socket: of this
Mac, or of another machine over SSH. Or to several reflectors at once.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/hero-dark.png">
  <img src="Docs/hero-light.png" width="1080" alt="The app's window: three transfers in progress, each with a Terminate button, and three that ended.">
</picture>

- **Activity:** the transfers in progress, with how much has gone each way, and a button that
  cuts one off. Transfers that ended while the app ran are listed below them.
- **Prompts:** requests that a rule with `confirm = true` allows, to allow or deny: in the
  window, from the menu bar, from the notification, from a panel over other windows, or from a
  Live Activity.
- **Unknown keys:** keys that clients offered and that belong to no identity, with the
  `git-reflector identities add` command that gives one to an identity.
- **Access refusals:** the requests the access rules refused of late: who asked for which
  repository, to fetch or to push, and whether no rule names them for it or the rule that
  decides doesn't allow it. With the `git-reflector repositories` command that adds a rule
  for it, or shows the rule to change. The reflector keeps these from 0.2 on; with an older
  one the pane stays empty.
- **Told of both:** the first time an unknown key is offered, and the first time an
  access refusal is kept, as a notification, in the panel over other windows, or as a Live
  Activity that goes by itself after a time you choose. Each of the two has its own tab of
  switches in Settings. From any of them one click shows it in the app.
- **Several reflectors:** connected all at the same time, each with its own panes in the
  window. The menu bar, the notifications, the panel and the Live Activities are of all of
  them, and say which reflector it is.
- **Metrics:** what the reflector counted since it started, laid out to be taken in at a
  glance: requests by decision, service and identity, connections, logins, upstream failures,
  bytes relayed, how long things take. Or all of its metrics as they are, each series written
  the way PromQL selects it, to search and to copy. Asked for anew every few seconds while the
  pane shows; the reflector counts with `metrics_listen` set.
- **Configuration:** the identities, access rules, rewrites and upstreams the reflector runs
  by. The API changes none of them, so these are for reading, with a way to the file.
- **Service:** the reflector as a service of your user, which is git-reflector's own
  `service install`, run from here: whether launchd has it running, and buttons to install it,
  restart it, install it again with launchd keeping its sockets, and remove it. And the
  control socket, turned on in the configuration file with the rest of the file left as it
  is, comments and all. This pane is there with no reflector to talk to, which is when it is
  needed.
- **Menu bar item:** the prompts and the transfers, without the window. The app is in the Dock
  only while its window or Settings is open; with both closed it is in the menu bar alone.

## Install

With Homebrew:

```bash
brew tap MOZGIII/tap
```

```bash
brew trust --formula MOZGIII/tap/git-reflector
```

```bash
brew install --cask MOZGIII/tap/git-reflector-swift-ui
```

That installs git-reflector itself as well, from the same tap, if Homebrew hasn't yet. Homebrew
takes the cask as trusted because it is named, and wants to be told of the formula the cask
brings with it, which is what the second line is for.

Or take the zip of the [latest release](https://github.com/MOZGIII/git-reflector-swift-ui/releases/latest)
and move `Git Reflector.app` out of it into Applications. Each zip has its SHA-256 beside it, in
a `.sha256`.

The app is for macOS 27 or later, on Apple silicon. It is not signed by a developer Apple
knows, nor notarized, so macOS won't start it the first time it is opened, however it was
installed: open it once, then allow it under Privacy & Security in System Settings, with
"Open Anyway".

The cask is in [the tap](https://github.com/MOZGIII/homebrew-tap), which writes a release into
it with a workflow of its own that a release here asks for.

## Run

The reflector needs a control socket: `control_socket = true` in its configuration. The socket's
path, if it isn't `~/.git-reflector/control.sock`, is set in the app's Settings. For a reflector
on another machine, see [below](#a-reflector-over-ssh).

The panes of the configuration have the reflector's configuration file under them, with "Open in
Editor". The app picks no editor of its own: the file opens as it would from Finder, until
Settings name an app, or a command to run in your login shell, as in `code {file}`.

The app runs on macOS 27 or later, and building it takes Xcode 27.3 or later.

Open `GitReflector.xcodeproj` in Xcode and run the `GitReflector` scheme, or build from the
command line:

```bash
xcodebuild -project GitReflector.xcodeproj -scheme GitReflector -derivedDataPath build build
```

That leaves the app in `build/Build/Products/Debug/Git Reflector.app`. The app has no sandbox, since it has to reach the reflector's
socket in the home folder, so it isn't one for the Mac App Store.

### Signing

How the project signs is in `Config/Signing.xcconfig`: ad hoc, with no account and no
certificate, which is enough to build, run and test on the Mac that built it. To sign as
yourself, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your team
there; git doesn't keep that file, so nobody's team gets committed. Xcode and the scripts both
go by it. A build for other people needs a Developer ID identity there, and notarization.

For one build, `CODE_SIGN_IDENTITY` and `DEVELOPMENT_TEAM` in the environment of a script go
before both files.

### The service and the control socket

Under Service the app runs the git-reflector it finds: the one the installed service runs, the
one your login shell has on its `PATH`, or one where Homebrew or git-reflector's installer puts
it. The service runs with the configuration the reflector says it has, or the one git-reflector
finds by itself. Settings, under Service, name another git-reflector and another configuration,
as a file or as the folder one is in, and those go first. Install is `git-reflector --config <file> service install`, with `--socket-activation` when
the switch is on; Uninstall is `service uninstall`; Restart is launchd's
`launchctl kickstart -k`, which leaves the service as it is installed. What the command said
shows under the buttons.

"Turn On in the Configuration" writes `control_socket = true` into the configuration file: in
place of a `control_socket = false`, or by uncommenting the `# control_socket = true` the
starter configuration has, or as a new line after the last key before the first table.
Nothing else in the file changes. The file is checked with `git-reflector validate`
afterwards, and put back as it was if git-reflector won't take it. Only a TOML configuration is
changed this way; one in JSON or YAML is left for you. The reflector reads the setting when it
starts, so it takes a restart, or an install, to be there.

### Several reflectors

Settings, under Reflectors, list the reflectors the app connects to. "Add Reflector…" adds one,
on this Mac or on another machine, with a name if you want to call it something. The app is
connected to all of them at once and answers the prompts of each: an answer goes to the
reflector that asked, wherever you give it. With more than one, the sidebar has them in a box at
its top, and the panes show the one picked there. The box is a list of up to three, and with more
a switcher, which opens a list to pick from; Settings can have it be either, however many there
are. The menu bar sums up more than three. There is no limit to how many; it is made for up to
fifteen or so. What tells you of prompts, keys and refusals says which reflector it is of, and
the switches for that in Settings hold for all of them.

Service is about this Mac alone: the reflector at the default control socket, or else the first
with a local socket. It is in the sidebar while the window shows a reflector with a local socket.

### A reflector over SSH

In Settings, under Reflectors, pick "Over SSH" for one and give the destination as you would give
it to `ssh`: `user@host`, or a `Host` of your `~/.ssh/config`. The app then runs the `ssh` of
macOS and forwards the control socket over it, so your ssh configuration, keys, agent and known
hosts all count. The control socket is looked for where git-reflector puts it, unless you name
another.

It is mostly for another machine, but anything ssh gets to will do: a virtual machine, or another
user of this Mac, whose socket isn't open to you. Give a reflector one way only. The app can't
tell that a socket and an ssh destination lead to the same one, and would show its prompts twice.

- Log in as the user the reflector runs as. It takes nobody else on its control socket.
- ssh has to get in without asking anything: with a key that needs no passphrase typed, or one
  in the agent, and to a host it knows already. The app never accepts a host key for you;
  connect once in Terminal to do that.
- The server has to let that user run a command and forward Unix sockets
  (`AllowStreamLocalForwarding`), as OpenSSH's does unless told otherwise.
- The machine it is on is one with a Unix shell. On Windows the control socket is a named pipe,
  which ssh doesn't forward.

The service and the configuration file of a remote reflector are out of the app's reach: there
is no "Open in Editor", no Service in the sidebar while the window shows it, and the
`git-reflector` commands the app offers to copy are to be run where the reflector is. When the
connection drops the app logs in again, less and less often, up to once a minute. While it holds
and no reflector answers over it, the app logs in anew now and then all the same, in case the
control socket is elsewhere by now. ssh ends with the app.

## Without a reflector

The package has a mock reflector. It serves the control API on `/tmp/git-reflector-mock.sock`
and makes things happen: transfers, a prompt every so often, an unknown key.

```bash
swift run --package-path ReflectorKit mock-reflector
```

Then set that path in the app's Settings, or start the app with it:

```bash
"build/Build/Products/Debug/Git Reflector.app/Contents/MacOS/Git Reflector" -socketPath /tmp/git-reflector-mock.sock
```

A socket named like that is for that run alone: the app connects to it and to none of the
reflectors in Settings, and keeps no change made to them there.

With `--still` the mock has one transfer, one prompt and one unknown key, and nothing happens
until the app asks for it. A path after the options puts the socket elsewhere.

## Layout

- `GitReflector.xcodeproj`: the app's project. The `GitReflector` folder is in it as it is on
  disk, so a new file needs no change to the project.
- `GitReflector`: the app. `AppIcon.icon` is git-reflector's icon as an Icon Composer document.
- `ReflectorKit`: a Swift package with the control API and no UI. The types of
  `api/control.openapi.json`, the state a client keeps from a snapshot and the changes after it,
  and HTTP/1.1 over a Unix socket, which `URLSession` doesn't do. Its `ReflectorMock` is the
  mock reflector, as a library for the tests and as the `mock-reflector` command.
- `GitReflectorActivity`: the widget extension that draws a prompt's Live Activity, and
  `GitReflectorShared`: what it and the app both have.
- `GitReflectorTests`, `GitReflectorUITests`: the app's tests.
- `Scripts`: the scripts that test, build, format and pack, for you and for CI.
- `Docs`: the pictures of the app at the top of this file.

The app's text is in `Localizable.xcstrings`, a string catalog, in the app and in the
extension, in English only so far. Xcode keeps a catalog in step with the code when it builds;
`Scripts/sync-strings` does for a build made without it.

What the app does it also writes to the log of macOS, under the app's bundle identifier:

```bash
log stream --level debug --predicate 'subsystem == "com.github.mozgiii.git-reflector-swift-ui"'
```

The names of repositories, identities and peers are private there: they show in a log read on
the Mac that wrote it, and not in one sent on.

## Test

```bash
xcodebuild test -project GitReflector.xcodeproj -scheme GitReflector -destination 'platform=macOS' -derivedDataPath build
```

That is the scheme's Test action, Command-U in Xcode, and it runs three sets of tests:

- **The package's** (`ReflectorKit/Tests`): the API's types, the state kept from the stream,
  the HTTP parser, and the client against the mock reflector. `swift test --package-path
  ReflectorKit` runs these alone, in a second.
- **The app's** (`GitReflectorTests`): what the app does with the reflector's state, against a
  fake one that the test drives: connecting and connecting again, prompts, notifications, the
  transfers that ended, the settings. What each screen says and what its buttons do, read and
  pressed the way VoiceOver would, with no window on the screen (`Screen.swift`). And pictures of
  the panes, in light and in dark.
- **The UI's** (`GitReflectorUITests`): the app itself, started against the mock reflector and
  used as a user would, down to what the reflector was then asked.

No test needs a reflector, or reads or changes the settings of the app as you use it: the UI
tests start it with `GIT_REFLECTOR_SETTINGS` set, a name to keep settings of their own under.
Nor does one bring up an editor, but for the one that opens a file of its own in TextEdit, and
quits it: started with `GIT_REFLECTOR_EDITOR_LOG` set to a file's path, as the UI tests start it,
the app writes there which app "Open in Editor" would have opened the file in, and opens none. A
command is run all the same, and the tests' own only write a file.

Nor does a test touch the reflector you have as a service. The unit tests have a launchd and a
git-reflector of their own that only write down what they were asked; the UI tests start the
app with `GIT_REFLECTOR_SERVICE_PROGRAM`, `GIT_REFLECTOR_SERVICE_LAUNCHCTL` and
`GIT_REFLECTOR_SERVICE_AGENT` set, which name two scripts to run in place of git-reflector and
launchctl, and a file to take for the launch agent.

The tests of the way over SSH run a real `sshd` on the loopback interface, as you, on a port and
with keys made for the test. The app is told of it with `GIT_REFLECTOR_SSH_CONFIG`, a file that
ssh reads in place of your own configuration.

For a reflector that really is on another machine there is `Scripts/test-remote`. It starts
Debian in [QEMU](https://www.qemu.org) (`brew install qemu`), installs a git-reflector release
there as a service, and runs `AnotherMachine` of the app's tests against it: the way there, a
client that asks and is answered, a reflector that restarts, a machine that falls silent. The
first run downloads some 400 MB; after that it takes about three minutes. Other runs pass these
tests over.

### Pictures of the panes

`GitReflectorTests/Snapshots` has a picture of each pane that has something in it, and a test
fails when a pane no longer looks like its picture. The empty panes have none: their layout is
the system's, and it moves between versions of macOS. What it looks like then is attached to the
test's result, and kept in the temporary directory, at a path the failure names.

The pictures are of the macOS that `Snapshots/macOS.txt` names, and count there alone: on any
other the test is skipped, and says so. After a change that is meant to show, make
the pictures again and look at what changed in them:

```bash
TEST_RUNNER_SNAPSHOT_RECORD=1 xcodebuild test -project GitReflector.xcodeproj -scheme GitReflector -destination 'platform=macOS' -derivedDataPath build -only-testing:GitReflectorTests
```

The pictures are made by the machine that runs the tests, and another one can draw a letter's
edge differently. A small share of pixels may differ for that. If the pictures made on your Mac
don't pass in CI, the ones CI made are in the `test-results` it keeps from a failed run.

### The pictures in this file

The pictures at the top of this file are taken, not drawn, and `Scripts/screenshot` takes them
anew, after a change that shows in them:

```bash
Scripts/screenshot
```

It runs `GitReflectorUITests/Screenshots.swift`, which the tests otherwise skip: the app
against the mock reflector with a few transfers going and a few just ended, once in light and
once in dark, whichever the Mac is in. The window is pictured with its shadow, before the color
GitHub has behind a README in that mode, so the picture has no edge on the page; this file
shows the one that fits the reader's mode. What is in the pictures is in that file, to change
there. It needs what the UI tests need: a Mac that is unlocked and left alone meanwhile.

### Notifications, the panel and Live Activities

A prompt lasts a minute, so that it reaches the user matters more than anything else the app
does. Besides the window and the menu bar there are three ways it does, each with its own
settings.

A notification of macOS, which has the last word on it. macOS asks the user once whether the
app may notify, takes a banner left unanswered for a no, and from then on drops the app's
notifications without telling it. So the app asks macOS what it allows, at its start and
whenever it comes to the front, and says so in Settings and under the prompts when
notifications are wanted and macOS has them off. macOS also shows none while the screen is
shared or recorded, or in a Focus, and it puts two actions in a menu named Options: Settings
let the user have Allow alone instead, which gets a button.

A panel of the app's own, over other windows, with Allow and Deny as buttons. macOS has no say
in it. When a prompt goes, the next one takes its place, so there, in the menu bar and in the
window a click counts only once the prompts have held still for half a second.

A Live Activity, which macOS 27.3 and later show by the menu bar: a capsule with the time
left, which opens into the prompt with Allow and Deny. It is drawn by a widget extension inside
the app, `GitReflectorActivity`. Its buttons are links the app opens, not App Intents: macOS
runs an app's intents only for an app signed by a team, and links work however the app is
signed. Anything on the Mac can open a link, so an answer counts only with a token the app
makes up at each start, which only the app and its Live Activities know. macOS brings an app to
the front to open a link; the app steps back to where the user was. Switched on while prompts
wait, those show too. On an older macOS the setting is there and can't be switched on.

The tests have the app's side of both with stand-ins. The UI tests have the real things: the
notification on the screen, answered from its menu and from its one button, with the app in
front and behind another, taken back when the prompt closes, the reflector goes or the app
quits; the panel likewise; the Live Activity in the menu bar, answered there from another app,
gone with the prompt and with the app, and deaf to a link with a made-up token; and the
warnings where macOS has notifications off.

For that the UI tests flip the switch for the app's notifications in System Settings, as a user
would, and leave it on. No machine starts with it on, CI's included. And the test plan takes
screenshots, not a recording of the screen: a recording is a shared screen to macOS, and no
notification shows.

### Socket activation

A reflector installed with `--socket-activation` has its socket held by launchd, which changes
what a client sees: the socket takes a connection while the reflector is still starting, or
starts it. The app waits there, and says that it is connecting, and not that there is no
reflector. When the state doesn't come it waits longer before each new try, up to five seconds,
so that a reflector that can't start isn't started over and over. The tests have both, with a
mock that takes connections before it answers them.

### CI

`.github/workflows/dev.yml` runs on every push. It has `_code.yml` do the work, and that takes
its jobs from `.github/actions/plan`: each mode in `modes.ts` on each platform in
`platforms.ts`. A mode is one of the scripts in `Scripts`, so what CI runs is what you run:

```bash
Scripts/test-package          # the package's tests
Scripts/test-app              # the scheme's test plan
Scripts/check                 # these three, one after another:
Scripts/format --check        # swift-format, strictly, and the project file as Xcode writes it
Scripts/sync-strings --check  # the string catalogs have every text the code has
Scripts/build-app             # the app as it is released
Scripts/version-settings      # what a tag builds the app as
```

The checks are one job because each job takes a runner, and GitHub has few with Xcode 27: a job
that gets none in a quarter of an hour is cancelled.

CI also runs [typos](https://github.com/crate-ci/typos) over everything; `typos.toml` is where
a word it is wrong about goes.

`Scripts/format` and `Scripts/sync-strings`, without `--check`, put right what the
checks find. CI sets `WARNINGS=deny`, with which a warning fails the build; set it yourself to
see what CI will.

### Releases

`.github/workflows/release.yml` makes a release of a tag named `v1.2.3`: a draft, the app built
as version 1.2.3 and zipped by `Scripts/archive-app`, and the draft published with the zip and
the zip's checksum. The app in it is signed ad hoc, so macOS asks before it starts it the first
time; `_build.yml` says where signing as a developer and notarizing go. The workflow also runs
weekly without a tag, and then only builds.

```bash
git tag v1.2.3 && git push origin v1.2.3
```

The sources say no version, and nothing in them knows which release they are or who it goes
to: the project has 0.0.0 and build 0 in the place of a version, and that is what a build
with no tag is. A tag says what the app is built as, and `Scripts/version-settings` is where
that is written down. A version's tag, `v` and three numbers, is a release: the app is that version, and its
build is numbered the same, 1.2.3, so that builds are in the order of their versions whenever
they were made. A build that is to go to some users before the rest is a release like any
other, which is marked as a pre-release and has the mark taken off when it has proved good:
nothing is built again for that. Any other tag, such as `v1.2.3-rc1`, is a build for trying
out: it is named as its tag is, numbered 0, published as a pre-release to download, and left
out of Homebrew.

Once a version's release is out the workflow asks the tap to write it into the Homebrew cask. It keeps
no token for that: [Octo STS](https://github.com/octo-sts/app) gives it one for the run, which
the tap allows in its `.github/chainguard/git-reflector-swift-ui-release.sts.yaml`, to this
workflow, for a version's tag, and for starting the tap's workflows alone.

## License

This app is free software, under the GNU General Public License, version 3 and no other, as
git-reflector is. The text is in `LICENSE`.
