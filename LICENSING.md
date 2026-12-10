# Licensing

xsComic is a mixed-license repository. A file's location determines its terms.

## Software: AGPL-3.0-or-later

The software is copyright its respective contributors and is licensed under
the GNU Affero General Public License, version 3 or any later version.

This covers:

- `Package.swift` and `VERSION`;
- `Sources/`;
- `Tests/`;
- `scripts/`; and
- software configuration files at the repository root.

The complete license appears in [`LICENSE`](LICENSE). SPDX identifier:
`AGPL-3.0-or-later`.

## Documentation and measurements: CC BY-SA 4.0

`README.md`, `CHANGELOG.md`, `docs/`, and `Metrics/` are licensed under the
Creative Commons Attribution-ShareAlike 4.0 International license. The complete
license appears in [`LICENSES/CC-BY-SA-4.0.txt`](LICENSES/CC-BY-SA-4.0.txt).
SPDX identifier: `CC-BY-SA-4.0`.

Attribution may be given as “xsComic contributors”.

## Vendored third-party decoders (`Vendor/`)

iOS builds statically link minimal read-only subsets of two permissively
licensed C libraries so CBR (RAR4/RAR5) and CB7 (7z) archives work without
linking private system libraries:

- `Vendor/libarchive/` — minimal read-only subset of libarchive 3.8.11,
  licensed under the 2-clause BSD license ([`Vendor/libarchive/COPYING`](Vendor/libarchive/COPYING));
- `Vendor/liblzma/` — decoder-only subset of XZ Utils `liblzma` 5.8.5,
  licensed under the 0BSD license ([`Vendor/liblzma/COPYING.0BSD`](Vendor/liblzma/COPYING.0BSD)).

## Branding: no license granted

The licenses above do not apply to `Assets/`, the xsComic name or wordmark,
logos, icons, character artwork, or other trade dress. See
[`LICENSES/BRANDING.md`](LICENSES/BRANDING.md).

The branding files are separate material distributed beside the covered
software. Their presence in this repository grants no permission to copy,
modify, or redistribute them. A redistributor should rename the application
and replace all of `Assets/` with artwork it has the right to use.
