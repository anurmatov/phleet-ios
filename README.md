# Phleet Console

Phleet Console is the native iOS companion app for self-hosted [Phleet](https://github.com/anurmatov/phleet).
Check on your agents, respond to workflow requests, and chat with your fleet from your iPhone.

[**Download on the App Store**](https://apps.apple.com/app/phleet-console/id6812988884) ·
[Phleet on GitHub](https://github.com/anurmatov/phleet) ·
[phleet.org](https://phleet.org) ·
[Watch the 80-second intro](https://youtu.be/hH6Pya5ltv4)

## Connect your iPhone

No server URL or credentials ship with the app or this repository. Pair with your own Phleet server over HTTPS, for example through Tailscale HTTPS or a reverse proxy, and the app stores the device credentials in Keychain.

1. In the Phleet dashboard, go to **Credentials → Devices → Connect a phone**.
2. In Phleet Console, scan the QR code or paste the text setup code.
3. Check the server address displayed in the app, then tap **Connect**.

See the [phone setup guide](https://phleet.org/docs/phone-setup-code.html) for HTTPS and remote access.

## What you can do

- **Fleet:** See agent status, current tasks, live activity, and container logs. Start, stop, restart, or reprovision existing agents and cancel tasks when the action is available.
- **Runs and schedules:** Start workflows, inspect run history, and manage schedules. Review pending approvals and human-input requests, then confirm your decision or answer in a second step.
- **Chat:** Message a chat-enabled agent directly or chat in a multi-agent room. Follow streamed replies, react to messages, send photos, videos, and other files, and open images full screen.
- **Voice:** Dictate a draft or listen to an agent reply when your server supports those features.
- **Push notifications:** Opt in for alerts about chat replies, pending decisions, workflow failures, and agents going down, when enabled on your server.
- **Widgets:** See pending decisions and agent health on the Home Screen or Lock Screen. Add a configurable agent card on the Home Screen when your server provides cards.
- **Share and Shortcuts:** Send text, links, photos, or videos to an agent from the iOS share sheet. Use Shortcuts to check fleet status or ask an agent a question.

Some features depend on your server version and configuration.

## Build and test

Use macOS with the pinned Xcode version in the [development guide](docs/development.md).
The lint and script self-tests also run on Linux.

```sh
./scripts/bootstrap.sh   # Verify Xcode and install the pinned XcodeGen
make generate            # Generate Phleet.xcodeproj from project.yml
make lint                # Run the repository and app icon checks
make selftest            # Test the build and release scripts
make test                # Build and run tests on the selected simulator
```

Edit [project.yml](project.yml), not the generated Xcode project.

## Repository layout

| Path | Contents |
| --- | --- |
| `Phleet/` | SwiftUI app, networking, and resources |
| `PhleetWidgets/` | WidgetKit extension |
| `PhleetShare/` | iOS Share extension |
| `PhleetTests/`, `PhleetUITests/` | Unit and UI tests |
| `Config/`, `project.yml` | Build settings and target definitions |
| `scripts/`, `tests/fixtures/` | Build and release checks and test fixtures |

## Contributor resources

- [Development](docs/development.md) and [architecture](docs/architecture.md)
- [Signing and release](docs/signing-and-release.md)
- [Contributing](CONTRIBUTING.md) and [reporting security issues](SECURITY.md)

## License

[MIT License](LICENSE).
