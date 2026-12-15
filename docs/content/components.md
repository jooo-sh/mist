---
title: Components
description: Card types and their fields.
---

Agents send cards as a fenced `mist-ui` code block with JSON in it:

```mist-ui
{"type": "ticker", "symbol": "AAPL", "name": "Apple Inc.", "price": 231.40, "change": -2.15, "changePercent": -0.92, "spark": [234.1, 233.6, 232.2, 232.9, 231.8, 231.4]}
```

A block can hold one node or an array of them. Containers have `children`. The JSON has to parse strictly, so no comments or trailing commas.

The skill also asks agents to send a line of text with each card, to only use real data, and to only send cards in reply to `[via mist app]` messages.

## Layout

| Type | Fields |
| --- | --- |
| `card` | `title`, `subtitle`, `icon` (SF Symbol or emoji), `color`, `badge`, `children` |
| `vstack`, `hstack` | `spacing`, `align` (leading, center, trailing), `children` |
| `grid` | `columns` (1–4), `children` |
| `divider`, `spacer` | |

## Content

| Type | Fields |
| --- | --- |
| `text` | `text` (inline markdown), `style` (hero, title, headline, body, subheadline, caption, mono), `color`, `align` |
| `metric` | `label`, `value`, `prefix`, `unit`, `delta`, `deltaPercent`, `icon`, `caption` |
| `ticker` | `symbol`, `name`, `price`, `currency`, `change`, `changePercent`, `spark` |
| `chart` | `kind`, `title`, `caption`, `height`, `series` or `data` |
| `progress` | `label`, `value`, `total`, `valueLabel`, `caption`, `color` |
| `gauge` | `label`, `value`, `min`, `max`, `unit`, `color` |
| `list` | `items` of `{title, subtitle, trailing, icon, color, trailingColor}` |
| `table` | `columns` (strings), `rows` (arrays) |
| `badge` | `text`, `color` |
| `callout` | `title`, `text`, `icon`, `color` |
| `countdown` | `to` (ISO 8601 with timezone), `label`, `doneText` |
| `image` | `url`, `height`, `caption` |
| `map` | `lat`, `lon`, `title`, `subtitle`, `spanKm` |
| `link` | `url`, `title`, `subtitle`, `icon` |
| `embed` | `url` |

### Charts

`kind` is `line`, `area`, `bar`, `point`, `pie` or `donut`. `x` can be a string, a number or an ISO date. With only one series you can put `data` on the chart itself.

```mist-ui
{"type": "chart", "kind": "bar", "title": "Steps", "series": [
  {"name": "Steps", "color": "teal", "data": [{"x": "Mon", "y": 8200}, {"x": "Tue", "y": 10450}, {"x": "Wed", "y": 6900}]}
]}
```

## Media

| Type | Fields |
| --- | --- |
| `voice` | `text` (read out by the gateway's TTS), `caption`, `url`, `duration` |
| `song`, `album`, `podcast`, `video` | `url`, `title`, `artist`, `album`, `artwork`, `preview` |

For music and video, the URL is usually enough. Mist looks up the title and artwork itself:

```mist-ui
{"type": "song", "url": "https://open.spotify.com/track/..."}
```

If the chat is also read on other channels, `[[tts:text]]` is a better choice than `voice`.

## Interactive

| Type | Fields |
| --- | --- |
| `poll` | `question`, `options`, `multiple`, `votes` |
| `buttons` | `items` of `{label, send, icon, style, url}` |
| `checklist` | `title`, `items` of `{text, done}` |

When someone votes, the agent gets a message like `Voted “X” on “Question”`. A button sends its `send` text (or its label) as a message, or opens `url` if it has one.

## Colors

`accent`, `green`, `red`, `orange`, `yellow`, `blue`, `purple`, `pink`, `teal`, `mint`, `gray`, or a hex value like `#FF8800`.

## Example

```mist-ui
{"type": "card", "title": "December budget", "icon": "creditcard", "children": [
  {"type": "grid", "columns": 2, "children": [
    {"type": "metric", "label": "Spent", "value": 1240.5, "prefix": "$"},
    {"type": "metric", "label": "vs. November", "value": -86.2, "prefix": "$", "deltaPercent": -6.5}
  ]},
  {"type": "progress", "label": "Of monthly budget", "value": 1240.5, "total": 1600, "color": "orange"},
  {"type": "buttons", "items": [{"label": "Break it down", "send": "break down my spending by category"}]}
]}
```

## Testing

Launch a debug build with `-componentGallery` (Edit Scheme → Run → Arguments) to see every card type with sample data.
