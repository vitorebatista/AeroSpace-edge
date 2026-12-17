#!/usr/bin/env bash
# Generates subcommandDescriptionsGenerated.swift from the `description:` frontmatter of each
# docs-md/commands/*.md page.
cd "$(dirname "$0")/.."

entries() {
    for file in docs-md/commands/*.md; do
        if grep -q 'exec-and-forget' <<< "$file"; then
            continue
        fi
        subcommand=$(basename "$file" | sed 's/\.md$//')
        desc="$(sed -n 's/^description: //p' "$file" | head -1)"
        echo "    [\"  $subcommand\", \"$desc\"],"
    done
}

out_file=./Sources/Cli/subcommandDescriptionsGenerated.swift
cat <<EOF2 > "$out_file.tmp"
// FILE IS GENERATED FROM docs-md/commands/*.md files
// TO REGENERATE THE FILE RUN script/generate.sh

let subcommandDescriptions = [
$(entries)
]
EOF2

# Replace only on change, so the mtime (and the incremental build) is kept
if cmp -s -- "$out_file.tmp" "$out_file"; then rm -- "$out_file.tmp"; else mv -- "$out_file.tmp" "$out_file"; fi
