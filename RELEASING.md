# Releasing

Swift Package Manager reads versions from git tags, so a release is a tag. Versions here are this SDK's own; they do not follow the JavaScript packages.

1. Set the version in `Sources/FishAgent/Version.swift` and add a section to `CHANGELOG.md`. The SDK sends this version to the backend in the `X-Fish-SDK` header.
2. Run `swift test`, and build the example for a simulator. CI also checks that nothing in the public API was renamed or removed since the last tag; a change that does needs a major version.
3. Merge to `main`, then tag that commit with the plain version and push the tag:

   ```sh
   git tag 1.0.0 && git push origin 1.0.0
   ```

   CI fails on a tag that does not match `Version.swift`. Use plain semantic versions, without a `v`.

A pushed tag cannot be taken back once apps have resolved it. Fix forward with a new version.
