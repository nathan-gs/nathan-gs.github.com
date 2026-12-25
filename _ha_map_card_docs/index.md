---
permalink: /docs/ha-map-card/
title: Overview
description: Documentation for custom:map-card, a map card for Home Assistant with vector base maps, WMS and tile layers, history trails, GeoJSON and plugins.
section: Getting started
nav_order: 1
---
{% raw %}
# Home Assistant Map Card

`custom:map-card` is a map card for Home Assistant dashboards. It covers what the built-in map card does and adds the things that card leaves out, such as WMS layers, styled history trails, GeoJSON and plugins.

![An example of the custom:map-card](/docs/ha-map-card/images/ha-map-card-pm25.png)

> Home Assistant has a [native map card](https://www.home-assistant.io/dashboards/map/). If you don't need the features below, it may be the better choice.

## What it does

- **Base map**: Home Assistant's own OpenStreetMap vector map by default, with style presets and recoloring, or any raster tile server. See [Base map](/docs/ha-map-card/base-map/).
- **Layers**: WMS, raster tile and vector overlays, with a layer control or one-tap buttons. Layers can follow a date or time. See [Layers](/docs/ha-map-card/layers/).
- **Entities**: markers showing a picture, icon, state or attribute, with badges, accuracy circles and heading rotation. See [Entities](/docs/ha-map-card/entities/) and [Markers](/docs/ha-map-card/markers/).
- **Who is where**: a pill marker that shows a person together with the zone they are in. See [Place pill](/docs/ha-map-card/place-pill/).
- **History**: trails for a fixed range, a relative range, or a date picker on the dashboard, with color gradients over time. See [History](/docs/ha-map-card/history/).
- **Dynamic entities**: wildcards, include and exclude filters, `geo_location` sources and visibility conditions. See [Dynamic entities](/docs/ha-map-card/dynamic-entities/).
- **GeoJSON**: zones, routes and encoded polylines from entities or URLs. See [GeoJSON](/docs/ha-map-card/geojson/).
- **Templates**: Home Assistant templates in URLs, icons and pictures. See [Templates](/docs/ha-map-card/templates/).
- **Plugins**: extend the map with your own code. See [Plugins](/docs/ha-map-card/plugins/).

## Start here

1. [Install the card](/docs/ha-map-card/installation/)
2. [Add your first map](/docs/ha-map-card/quick-start/)
3. Look up options in [Card options](/docs/ha-map-card/card-options/) and [Entities](/docs/ha-map-card/entities/)

## All pages

| Page | What it covers |
|------|----------------|
| [Installation](/docs/ha-map-card/installation/) | HACS and manual install |
| [Quick start](/docs/ha-map-card/quick-start/) | A first card and a fuller example |
| [Examples](/docs/ha-map-card/examples/) | Practical YAML examples for common setups |
| [Full config](/docs/ha-map-card/full-config/) | Every configuration directive, table and YAML template on one page |
| [Card options](/docs/ha-map-card/card-options/) | Every card-level option |
| [Entities](/docs/ha-map-card/entities/) | Every per-entity option |
| [Dynamic entities](/docs/ha-map-card/dynamic-entities/) | Wildcards, filters, geo location sources, conditions |
| [Markers](/docs/ha-map-card/markers/) | Circles, badges, clustering and spreading |
| [Place pill](/docs/ha-map-card/place-pill/) | The `display: pill` marker |
| [History](/docs/ha-map-card/history/) | History ranges, the date picker, color gradients |
| [Base map](/docs/ha-map-card/base-map/) | Vector styles, presets, raster tiles, zoom, non-geographic maps |
| [Layers](/docs/ha-map-card/layers/) | WMS, tile and vector overlays, layer buttons |
| [GeoJSON](/docs/ha-map-card/geojson/) | GeoJSON and polylines from entities or URLs |
| [Templates](/docs/ha-map-card/templates/) | Templates in URLs, icons and pictures |
| [Styling](/docs/ha-map-card/styling/) | CSS `::part()` hooks and RTL layout |
| [Plugins](/docs/ha-map-card/plugins/) | Using, finding and writing plugins |
| [Troubleshooting](/docs/ha-map-card/troubleshooting/) | Common problems and their fix |
| [Development](/docs/ha-map-card/development/) | Building the card and contributing |

## More

- [Showcase gallery](https://nathan.gs/ha-map-card/): examples contributed by users
- [Community thread](https://community.home-assistant.io/t/map-card-a-slightly-improved-map-card/693088): general discussion
- [Source and issues on GitHub](https://github.com/nathan-gs/ha-map-card)
{% endraw %}
