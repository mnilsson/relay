# Relay

A read-only Kafka viewer for macOS. The window uses AppKit and WebKit. A Rust process uses librdkafka to query brokers. The two communicate over stdin and stdout. There is no HTTP listener.

## Run

Open Relay.app. The example connection uses `localhost:9092`. Open **Connections** to configure your broker. For Docker networks, Relay starts a temporary client container using the locally built `relay-kafka:local` image. It leaves the Kafka cluster untouched.

- Open a partition on the map to read its messages. Select a single partition to set a starting offset.
- The latest view reads the last 50 offsets per selected partition and shows up to 50 records. The combined view sorts by timestamp. Compaction and transactions can leave gaps. Search filters only the loaded batch. Fields are limited to 32 KiB each, with binary data displayed in hex.
- Consumer lag is summed over committed offsets on visible user topics. An uncommitted partition has no measured lag. The map shows commits, not live partition ownership. Relay manually assigns partitions without subscribing or committing.
- Press ⌘R to refresh. The default interval is 30 seconds.

## Connections

Click **Connections** or press ⌘, to edit a profile or add a new one. Enter a name and comma-separated bootstrap addresses. Choose **This Mac** for brokers reachable directly, or **Docker network** and enter the network name. The client must be able to reach the advertised broker addresses.

**Test connection** reads cluster metadata without saving changes or switching clusters. **Save & connect** applies the profile immediately and remembers it for next launch. To switch, select a saved profile and click **Connect**. To remove an inactive profile, select it and confirm removal.

The editor supports plaintext, TLS and SASL with PLAIN or SCRAM. Additional properties use librdkafka names. Passwords and property values are stored in plain text in the local user’s settings. There is no MSK IAM token provider in this build.

Relay uses the previous single connection until you save profiles. It leaves the original file untouched.

## Build locally

Requires macOS, the Xcode command line tools, Rust 1.93 or later, OpenSSL, pkg-config, and Docker with BuildKit. Run `./build.sh` to build the Docker client and the locally signed `target/Relay.app`, then `open target/Relay.app`. The native client links against the local OpenSSL installation. Run `cargo test --locked` for the Rust tests.

Use `./build.sh --app-only` to skip Docker. Docker network connections still require `docker build -t relay-kafka:local .` on the Mac running Relay.

## GitHub builds

Every push and manual **Build Relay** run tests the Rust client and builds Relay for Apple silicon with OpenSSL included. The workflow signs the app with Developer ID, submits it to Apple for notarization, then staples and validates the ticket before packaging. Download `Relay-macOS-arm64.zip` from the run’s artifacts.

To rotate the signing identity, export the **Developer ID Application** certificate and private key together as a password-protected `.p12`, then update both repository Actions secrets from the repository directory.

```sh
base64 -i /path/to/DeveloperID.p12 | gh secret set MACOS_CERTIFICATE_P12_BASE64
gh secret set MACOS_CERTIFICATE_PASSWORD
```

For notarization, set `APPLE_ID` to the Apple Account email for the signing team and `APPLE_APP_SPECIFIC_PASSWORD` to an [app-specific password](https://support.apple.com/en-us/102654) generated for Relay. The workflow reads the team ID from the app signature.

```sh
gh secret set APPLE_ID
gh secret set APPLE_APP_SPECIFIC_PASSWORD
```
