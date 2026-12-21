# SQLite.swift 0.16.0

This is the upstream MIT-licensed library pinned at commit
[`964c300fb0736699ce945c9edb56ecd62eba27a3`](https://github.com/stephencelis/SQLite.swift/tree/964c300fb0736699ce945c9edb56ecd62eba27a3).
Files under `Sources/SQLite` are upstream bytes; the additional `LICENSE.txt`
is the upstream license, copied as an application resource. The adjacent
`Package.swift` and Linux module map are maintained by myCoder, not upstream.

The macOS build still links the Apple SDK's SQLite. Linux checks, where
applicable, require the system SQLite headers (`libsqlite3-dev`); this local
package does not fetch the optional CSQLite or SQLCipher providers.
Upgrade only by explicitly reviewing a new upstream pin and regenerating
the source and license verification values, not as part of a build.
