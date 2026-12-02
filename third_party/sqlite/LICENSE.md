# SQLite: public domain

The files `sqlite3.c` and `sqlite3.h` in this folder are the SQLite
amalgamation, version **3.54.1**, unmodified, from
<https://sqlite.org/2026/sqlite-amalgamation-3540100.zip>
(SHA3-256 `92281c86e2957f9b9305890f9ac04204caa7b677cc868dc326d942689df28e30`,
as published on <https://sqlite.org/download.html>).

SQLite is by D. Richard Hipp and the SQLite developers
(<https://sqlite.org>). Its authors have dedicated the code to the public
domain; see <https://sqlite.org/copyright.html>. In place of a legal notice,
the source carries this blessing:

> May you do good and not evil.
> May you find forgiveness for yourself and forgive others.
> May you share freely, never taking more than you give.

otb compiles `sqlite3.c` into an object file (`build.sh` / `build.cmd`, or
`tools/build-sqlite.sh`) and links it into the otb binary statically, so
otb does not depend on a system SQLite library.

To update: download the newer amalgamation zip from sqlite.org, check its
SHA3-256 against the download page, replace the two files, and update the
version and hash here and in `licenses/index.txt`.
