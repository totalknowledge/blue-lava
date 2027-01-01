# Blue Lava Licensing

Copyright (c) 2026 Bryan Patrick Coleman.

Blue Lava uses component-specific licensing.

## MIT components

The following components are licensed under the MIT License:

- Core.
- Player.
- Server.
- Redistributable patcher.
- Runtime modules.
- SDK.
- Sulfur integration.
- Wardrobe integration.
- Examples.
- Reusable runtime libraries.
- General repository infrastructure.

The complete MIT text is in `LICENSES/MIT.txt`.

The plural rules and the number, date and currency formats in `modules/ui/source/bluelava/modules/ui/locale_data.d` are generated from the Unicode CLDR under the Unicode License v3. Its text is in `LICENSES/Unicode-3.0.txt`.

## GPL-3.0-or-later components

The following development-only components are licensed under GNU GPL version 3 or later:

- Designer.
- Builder.
- Development CLI.
- Designer-specific extensions.
- Development-only tooling.

The complete GPL text is in `LICENSES/GPL-3.0-or-later.txt`.

Development-only functionality must remain separate from redistributable runtime functionality. The MIT-licensed runtime must not acquire dependencies on GPL-licensed development tooling. Reusable functionality required by both development and redistributable applications belongs in a separately licensed MIT library.

This licensing model does not impose the development tools' GPL license on independently created game content, assets, scripts or other user-created works merely because they were created using Blue Lava tooling.

Applicable source files use SPDX license identifiers. Third-party dependencies and assets retain their applicable license terms.
