#!/usr/bin/env bash
# Copies the documentation of ha-map-card (its docs/ folder) into the
# ha_map_card_docs collection, which is published under /docs/ha-map-card/.
# Takes the main branch, or a local checkout when given its path.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
if [ -n "${1:-}" ]; then
  set -- "$(cd "$1" && pwd)"
fi
cd "$root"
rm -rf _tmp_ha_map_card
if [ -n "${1:-}" ]; then
  src="$1"
else
  git clone --depth 1 https://github.com/nathan-gs/ha-map-card.git _tmp_ha_map_card
  src=_tmp_ha_map_card
fi

rm -rf _ha_map_card_docs docs/ha-map-card/images
mkdir -p _ha_map_card_docs docs/ha-map-card/images
cp "$src"/docs/images/* docs/ha-map-card/images/

for i in "$src"/docs/*.md; do
  echo "Creating docs page for $i"
  # The pages link to each other as relative .md files, which is what works
  # on GitHub. Here every page is a folder, so point the links at the
  # published URLs instead.
  #
  # They also show Home Assistant templates such as {{ states('...') }},
  # which are not Liquid: keep everything after the front matter raw.
  sed -E \
    -e 's|\]\(index\.md(#[^)]*)?\)|](/docs/ha-map-card/\1)|g' \
    -e 's|\]\(([a-z0-9-]+)\.md(#[^)]*)?\)|](/docs/ha-map-card/\1/\2)|g' \
    -e 's|\]\(images/|](/docs/ha-map-card/images/|g' \
    "$i" \
    | awk '{ print } /^---$/ && ++delimiters == 2 { print "{% raw %}" } END { print "{% endraw %}" }' \
    > _ha_map_card_docs/"$(basename "$i")"
done

# The overview is the landing page of the section.
sed -i '0,/^---$/s||---\npermalink: /docs/ha-map-card/|' _ha_map_card_docs/index.md

rm -rf _tmp_ha_map_card
