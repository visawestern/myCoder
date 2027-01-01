# SQLite.swift 0.16.0

This is the upstream MIT-licensed library pinned at commit
[`964c300fb0736699ce945c9edb56ecd62eba27a3`](https://github.com/stephencelis/SQLite.swift/tree/964c300fb0736699ce945c9edb56ecd62eba27a3).
Files under `Sources/SQLite` are upstream bytes except the single reviewed
myCoder savepoint correction in `Core/Connection.swift` (commit
`cceb52d6064e630fbe109e2a050fcb44369dc791`). Rolling back a savepoint does not
release its frame; the local fix releases it after rollback without committing
or rolling back a caller-owned outer transaction. The original upstream blob is
`00ba064c388c62d73897ffcbccbc5234efc9db7b`; the exact approved local blob is
`faba89784baf774970cebf1e88283cfe4105d6c1`. The upstream source tree (excluding
the separately copied license) is `90f423bc0e1b97c30149aa54192a2a1f15506aca`;
the approved local tree is `984fbd0e978423506d4757b9bb6896574ffdef0b`.

The offline verifier checks both trees by reconstructing the original upstream
tree with only that known blob substitution and independently checking the
complete physical local tree. The additional `LICENSE.txt` is the exact
upstream MIT license, copied as an application resource. The adjacent
`Package.swift` and Linux module map are maintained by myCoder, not upstream.

The macOS build still links the Apple SDK's SQLite. Linux checks, where
applicable, require the system SQLite headers (`libsqlite3-dev`); this local
package does not fetch the optional CSQLite or SQLCipher providers.
Upgrade only by explicitly reviewing a new upstream pin and regenerating
the source and license verification values, not as part of a build.
