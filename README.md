<p align="center">
  <img src="Assets/Brand/xsComic-lockup.png" alt="xsComic" width="420">
</p>

**xsComic** is a native macOS reader for CBR/CBZ/etc. I cooked it up
because I wanted to read *Beastars* (sue me), didn't want unvetted
third-party software on my work partition, and realized because Codex
could make something passable in five minutes.

I then decided to run an experiment: can an LLM — tools (entities?)
that have gained infamy for their wild preference for adding lines
over deleting them — successfully write aggressively footprint-optimized
software? And can it write code that's "good," not simply "working"?
Recent models (post-January '26, basically) have seemed, perhaps,
capable of doing so.

I believe the experiment to have been a success (particularly after
a few aggressive optimization passes with Gemini 4 Neon).

## Build and test

```sh
./scripts/build-and-run.sh
./scripts/run-tests.sh
```

Compiles directly with `clang` against macOS system frameworks and libraries (`AppKit`, `Metal`, `ImageIO`, `IOSurface`, `Accelerate`, `libcompression`, `libarchive`).

## License

Code is **AGPL-3.0-or-later**. Docs and measurements are **CC BY-SA 4.0**. The `xsComic` name and everything under `Assets/` are excluded; see [`LICENSING.md`](LICENSING.md).
