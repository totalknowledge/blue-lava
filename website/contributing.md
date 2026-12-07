# Contributing and support

## Report an issue

Use [GitHub Issues](https://github.com/totalknowledge/blue-lava/issues). Include your Blue Lava revision, the Sulfur and Wardrobe SDK versions, your platform, and the exact command and output. For rendering problems, include the GPU and driver. A small reproducible input helps isolate the problem.

## Submit a change

1. Follow the [source build guide](getting-started.md).
2. Keep the change focused. Use the established capability and provider boundaries when adding engine functionality.
3. Exercise affected Bazel targets. For changes that cross subsystems, also run `bazel build //...` and `bazel test //...`.
4. Open a pull request explaining the behavior, the verification you ran, and any changes to public interfaces or SDK requirements.

For website changes, install `website/requirements.txt` in a Python virtual environment, then run `python website/build.py`. The build generates the API reference and checks internal paths and anchors. Edit page content in `website/` and shared technical documentation in `docs/`.

## Donate

Please consider making a donation if Blue Lava is useful to you. Donations support new features, testing, documentation, and maintenance. Bug reports, code, and stars also help.

[Donate via GitHub Sponsors](https://github.com/sponsors/totalknowledge)

## Licensing

Redistributable runtime components and reusable libraries use MIT. Development-only tools, including the planned Designer, Builder, and development CLI, use GPL-3.0-or-later. The tools' GPL license does not apply to independently created games, assets, or scripts merely because they were made with Blue Lava.

[Licensing overview](https://github.com/totalknowledge/blue-lava/blob/main/LICENSE.md) · [MIT text](https://github.com/totalknowledge/blue-lava/blob/main/LICENSES/MIT.txt) · [GPL-3.0-or-later text](https://github.com/totalknowledge/blue-lava/blob/main/LICENSES/GPL-3.0-or-later.txt)
