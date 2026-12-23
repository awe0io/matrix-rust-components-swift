#!/usr/bin/env bash
# Assembles the XCFramework from already built libraries and publishes the release, on Linux.
#
# Compiling for Apple platforms needs a Mac; this step doesn't, it only packs files. macOS runners
# are often unavailable for hours (this step once waited through 25+ attempts), Linux ones aren't.
# Does what Tools/Release (macOS only) does, plus pointing Package.swift at this repository: that
# tool leaves the URL at matrix-org, where this fork's versions don't exist.
#
#   LIBS=<dir with lib-<target>/libmatrix_sdk_ffi.a> SDK=<matrix-rust-sdk checkout> RUST_REF=<branch> \
#   VERSION=<version> PROFILE=<cargo profile> REPO=<owner/repo> [DRY_RUN=true] Tools/ReleaseLinux/release.sh
#
# Needs cargo, python3, rsync, zip, and gh with a token unless DRY_RUN=true.
set -euo pipefail

: "${LIBS:?}" "${SDK:?}" "${RUST_REF:?}" "${VERSION:?}" "${PROFILE:?}" "${REPO:?}"
here=$(cd "$(dirname "$0")" && pwd)
package=$(cd "$here/../.." && pwd)
LIBS=$(cd "$LIBS" && pwd)
SDK=$(cd "$SDK" && pwd)
targets=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin)

[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || { echo "::error::Bad version $VERSION"; exit 1; }
if [ "${DRY_RUN:-}" != true ] && gh api "repos/$REPO/git/ref/tags/$VERSION" >/dev/null 2>&1; then
    echo "::error::Version $VERSION is already released"; exit 1
fi

args=()
for target in "${targets[@]}"; do
    mkdir -p "$SDK/target/$target/$PROFILE"
    cp "$LIBS/lib-$target/libmatrix_sdk_ffi.a" "$SDK/target/$target/$PROFILE/"
    args+=(--target "$target")
done
(cd "$SDK" && PATH="$here/bin:$PATH" cargo xtask swift build-framework --profile "$PROFILE" --prebuilt "${args[@]}")

generated=$SDK/bindings/apple/generated
framework=$generated/MatrixSDKFFI.xcframework
found=$(find "$framework" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | LC_ALL=C sort | paste -sd' ')
if [ "$found" != "ios-arm64 ios-arm64_x86_64-simulator macos-arm64_x86_64" ]; then
    echo "::error::Unexpected platforms in the framework: $found"; exit 1
fi

zip=$package/MatrixSDKFFI.xcframework.zip
rm -f "$zip"
(cd "$generated" && zip -qrX "$zip" MatrixSDKFFI.xcframework)
checksum=$(sha256sum "$zip" | cut -d' ' -f1)
echo "Checksum: $checksum"

rsync -a --delete "$generated/swift/" "$package/Sources/MatrixRustSDK/"
manifest=$package/Package.swift
sed -i -e "s|^let checksum = .*|let checksum = \"$checksum\"|" -e "s|^let version = .*|let version = \"$VERSION\"|" \
    -e "s|^let url = .*|let url = \"https://github.com/$REPO/releases/download/\\\\(version)/MatrixSDKFFI.xcframework.zip\"|" "$manifest"
for line in "let checksum = \"$checksum\"" "let version = \"$VERSION\"" \
    "let url = \"https://github.com/$REPO/releases/download/\\(version)/MatrixSDKFFI.xcframework.zip\""; do
    grep -qxF -- "$line" "$manifest" || { echo "::error::Package.swift lacks: $line"; exit 1; }
done

sha=$(git -C "$SDK" rev-parse HEAD)
cd "$package"
git add Package.swift Sources
git commit -qm "Bump to version $VERSION (matrix-rust-sdk/$RUST_REF $sha)"
git show --stat --format='%h %s' HEAD | cat
if [ "${DRY_RUN:-}" = true ]; then echo "Dry run: nothing pushed or released"; exit 0; fi

git push origin HEAD:main
# gh uploads to a draft and publishes it last, so the tag never exists without its framework.
gh release create "$VERSION" "$zip" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "$VERSION" --latest \
    --notes "https://github.com/${REPO%%/*}/matrix-rust-sdk/tree/$sha"
