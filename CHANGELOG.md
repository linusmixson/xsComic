# Changelog

## 2.2.1

- fixed iOS pinch-to-zoom locking out swipe page turns after zooming (now snaps
  cleanly back to Fit, resets to Fit on page turn, and allows edge-swiping past
  zoomed edges);
- overhauled iOS pinch & pan gesture handling with a VSync-paced 120 Hz
  ProMotion `CADisplayLink`, unified 2-finger midpoint zoom + pan, smooth
  double-tap zoom, and zoomed pan inertia;
- added `beta-reports-active` entitlement extraction and secure timestamps in
  `scripts/build-ios.sh` for TestFlight / App Store distribution builds.

## 2.2.0

- added native iOS & iPadOS 17+ app (`Sources/xsComicIOS/`, `scripts/build-ios.sh`)
  sharing the Objective-C/Metal core (`XSCArchive`, `XSCImageStore`,
  `XSCMetalRenderer`, `XSCReaderModel`);
- vendored minimal read-only `libarchive` 3.8.11 (BSD-2-Clause) and decoder-only
  `liblzma` 5.8.5 (0BSD) in `Vendor/` for App Store–safe CBR (RAR4/RAR5) and CB7
  (7z) support on iOS with zero private dylib linkage;
- added a folder-backed iOS Library with Series grouping (synced with
  `Files → On My iPhone → xsComic`), lazy Page-1 cover thumbnails, reading
  progress, container-UUID-safe last-page & direction persistence, and
  press-and-hold Share sheet for pages and two-page spreads;
- added the `xscomic.net` Cloudflare Worker + R2 release site in `site/`.

## 2.1.0

- fixed CBZ/DEFLATE decoding for streams requiring multiple `libcompression`
  pumps, plus a prefetch-to-visible race and decoder fallbacks for grayscale /
  unusual PNGs;
- replaced Lanczos-3 downscaling with linear-light Radial EWA Gaussian
  (`σ=0.55`) to cut halftone/screentone moiré and checkerboarding, and removed
  the seam gap between pages in two-page spreads;
- added per-book last-page and reading-direction resume, plus `File → Open
  Recent`;
- made the toolbar page counter directly editable (`⇧⌘G`), added auto-hiding
  toolbar in full screen with `⌘F` toggle, trimmed `Edit` to `Copy` (`⌘C`) for
  single pages or seamless two-page spreads, and added right-click copy on the
  canvas;
- cut cold image decode time nearly in half, made cached page lookups ~18×
  faster, sped up the Metal fragment shader 1.2–1.6×, and shrank the stripped
  `arm64` binary by 26% (~140 KB executable, ~192 KB `.app`).

## 2.0.0

Apple Silicon (`arm64`, macOS 14+) rewrite in Objective-C, AppKit, and Metal:

- dropped SwiftUI, Swift Concurrency, and Swift runtime linkage for a direct
  AppKit shell (`NSApplication`, `NSWindowController`, `NSToolbar`,
  `NSTableView`), cutting the Developer ID signed executable to 174 KB, the
  `.app` bundle to 218 KB, the stapled `.app.zip` to 101 KB, `.tar.xz` to 85 KB,
  and the themed DMG to 223 KB;
- replaced `NSImage`/SwiftUI rendering with `CAMetalLayer` and zero-copy
  `IOSurface` textures, an inline MSL Lanczos-3 downscaler with EXIF 1–8
  orientation, focal-point pinch zoom with no re-decodes on zoom/resize, and an
  `NSImageView` overlay only for multi-frame GIFs;
- switched off-screen cached pages to `kIOSurfacePurgeableVolatile`, added a
  32×32 chroma probe that repacks RGB-encoded grayscale pages to 8-bit `'L008'`
  via `vImage` (4× smaller), moved decoding to `CGImageSourceCreateImageAtIndex`,
  and added an `os_unfair_lock` synchronous cache-hit fast path (~596 ns);
- replaced upfront `bsdtar` extraction with `pread` random-access CBZ/ZIP
  (STORE, DEFLATE via `libcompression`, Zip64) and CBT/tar (<0.15 ms open, zero
  temp writes), in-process `/usr/lib/libarchive.2.dylib` for CBR/RAR and
  CB7/7z, and POSIX `opendir`/`readdir` with a flat byte arena and ASCII-fast
  natural sort (4,096 files in 1.83 ms);
- added predictive adjacent-volume pre-warming within 3 pages of volume
  boundaries and a 120 ms loading grace timer to prevent spinner flicker;
- replaced SwiftPM with direct `clang -arch arm64 -Oz -flto`, a single
  32-color 512×512 `Assets.car` (32 KB), binary `Info.plist`, and a 63-test
  Objective-C test/benchmark runner (`./scripts/run-tests.sh`).
- dropped Intel (`x86_64`) support; Intel Macs can stay on v1.0.0.

## 1.0.0

Initial xsComic release candidate:

- native macOS reader for CB7/7z, CBR/RAR, CBT/tar, CBZ/ZIP, and image folders;
- single-page and two-page LTR/RTL reading;
- bounded viewport-aware decoding, 64 MiB/12-entry cache, eight-page forward
  prefetch, two-page backward buffer, and tiny adaptive rereading bias;
- page sidebar, page jump, adjacent-volume continuation, keyboard navigation,
  fit/actual/custom zoom, pinch, and panning;
- primary xsComic icon and optional Azusa-inspired runtime icon;
- dependency-free SwiftPM build, byte-reproducible ZIP/tar packaging, themed
  drag-to-install DMGs, tests, benchmarks, and machine-readable footprint
  records;
- process-private archive extraction with traversal/symlink regression coverage
  and deterministic cleanup on replacement, failure, cancellation, and normal
  application exit;
- AGPL-3.0-or-later software and CC BY-SA 4.0 documentation/metrics, with
  branding expressly excluded from both license grants.
