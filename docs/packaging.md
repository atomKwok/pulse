# Local packaging

Run `scripts/package-app --check` on a Mac with Swift 6.2 and Ruby. This builds
both CPU architectures, verifies the app, makes a temporary disk image with an
Applications shortcut, checks its digest, and syntax-checks a cask. It discards
the results. It does not submit or publish anything.

For a persistent development build use `scripts/build-app-bundle`. Set
`UNIVERSAL=1` for a universal binary. The default identity is ad hoc. The
bundle is built in a staging directory before it replaces the local copy.

## Optional updates

Ordinary builds omit the update framework. To verify the optional integration
use `scripts/test-updater`. It fetches a checksum-pinned framework, builds with
a disposable public key and a reserved HTTPS domain, then verifies the ordinary
build again in an isolated directory. No update check is sent.

To configure an actual feed, first run `scripts/prepare-updater`. Set
`UPDATE_FEED_URL` to a public HTTPS address for the signed appcast and
`UPDATE_PUBLIC_KEY` to its base64 Ed25519 public key. Specify an increasing
positive integer `BUILD_NUMBER`. Keep the private key in the signing account's
Keychain. Both feed signature verification and bundle identifier matching are
required. Automatic checks start disabled. Users can enable them in About.

## Distribution preconditions

The following is a separate manual path for a future distribution decision.
CI never invokes it. Check the version, build number, licensing, signing team,
destination URLs, and update key before using this path. Use a fresh build
number for each distributed package.

`scripts/package-app --notarize` needs a Developer ID Application certificate
selected by `SIGNING_IDENTITY`, a preconfigured `NOTARY_PROFILE` in Keychain,
a full developer toolchain, and `BUILD_NUMBER`. This mode sends the app and
disk image to Apple, staples accepted tickets, checks the signed application
with Gatekeeper, and writes local artifacts under `dist/packages`. For a
configured updater, the feed generator also needs the corresponding signing
key. The output assumes downloads under the repository's versioned tag URL.

Nothing in the scripts publishes a tag, appcast, installer, or cask. Before
distribution, verify the appcast against the intended URL, preserve prior
feed entries as needed, test an upgrade from the previous build, and validate
installation on a clean Mac. Cask syntax validation alone does not exercise
installation or establish acceptance by a package registry.
