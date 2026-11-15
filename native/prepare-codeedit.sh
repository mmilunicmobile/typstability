#!/usr/bin/env bash
set -euo pipefail

checkouts=$1
languages="$checkouts/CodeEditLanguages/Sources/CodeEditLanguages/CodeLanguage.swift"
symbols="$checkouts/CodeEditSymbols/Sources/CodeEditSymbols/CodeEditSymbols.swift"

# SwiftPM's generated accessor checks the bundle root and the build directory.
# A signed macOS app stores its nested resource bundles in Contents/Resources.
if ! grep -Fq 'Bundle.main.url(forResource: "CodeEditLanguages_CodeEditLanguages"' "$languages"; then
    grep -Fq 'Bundle.module.resourceURL' "$languages"
    sed -i '' 's/Bundle.module.resourceURL/Bundle.main.url(forResource: "CodeEditLanguages_CodeEditLanguages", withExtension: "bundle").flatMap(Bundle.init(url:))?.resourceURL ?? Bundle.module.resourceURL/' "$languages"
fi

# The command-line SDK does not process this version's asset catalog. The
# component can use the system equivalents for the symbols its controls need.
if ! grep -Fq 'self.init(systemName: symbol' "$symbols"; then
    grep -Fq 'self.init(symbol, bundle: Bundle.module)' "$symbols"
    grep -Fq 'Bundle.module.image(forResource: named)' "$symbols"
    sed -i '' \
        -e 's/self.init(symbol, bundle: Bundle.module)/self.init(systemName: symbol == "chevron.up.chevron.down" ? "chevron.up.chevron.down" : "doc")/' \
        -e 's/Bundle.module.image(forResource: named)/NSImage(systemSymbolName: named, accessibilityDescription: nil)/' "$symbols"
fi

# SwiftUI's Xcode-only preview macro isn't included in the command-line SDK.
# The pinned package puts its preview declarations after the runtime code.
for file in "$checkouts/CodeEditSourceEditor/Sources/CodeEditSourceEditor/Find/PanelView/"*.swift; do
    if grep -q '^#Preview' "$file" && ! grep -q '^#if CODEEDIT_XCODE_PREVIEWS$' "$file"; then
        temp=$(mktemp "$file.XXXXXX")
        awk '/^#Preview/ && !preview { print "#if CODEEDIT_XCODE_PREVIEWS"; preview = 1 }
             { print }
             END { if (preview) print "#endif" }' "$file" >"$temp"
        mv "$temp" "$file"
    fi
done
