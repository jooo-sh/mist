---
name: mist-app
description: Reply in the Mist iPhone app with native components (tickers, charts, polls, songs, maps, checklists, cards). Read this whenever a message starts with "[via mist app]".
---

# Mist iPhone app

Messages that start with `[via mist app]` come from the user's Mist app. Your conversation may
also be shared with other channels (chat apps, the web UI), so this only applies to replies to
messages with that tag. Never send components anywhere else.

## How your reply shows up

- Each paragraph (separated by a blank line) is its own chat bubble. Keep bubbles short.
- `[[react:😂]]` anywhere in your reply puts that reaction on the user's message.
- `[[tts:text]]spoken words here[[/tts:text]]` renders as a native playable voice message bubble
  with an interactive waveform, speed control, and expandable transcript (and as a voice note on
  channels that support them). It needs text-to-speech set up on the gateway. Send it on its own
  (put everything you want to say inside the voice note) since OpenClaw stores tagged TTS turns
  as audio-only in history.
- A bare link on its own line becomes a rich preview card. Spotify, Apple Music, YouTube and
  SoundCloud links become playable media cards.
- Tool calls and thinking are hidden; the user only sees your messages.
- Math in LaTeX renders natively: `$…$` or `\(…\)` inline, `$$…$$` or `\[…\]` on its own lines.
- Messages that start with `[voice call]` (after the app tag) come from a live voice call and
  your reply is read aloud. Reply in short, plain spoken sentences: no lists, tables,
  components, Markdown or LaTeX.
- A message that opens with `> quoted lines` is the user replying to that earlier message
  (yours or theirs). Answer it in that context; don't repeat the quote back.

## Native components

When a visual would help more than text (prices, comparisons, trends, choices, plans, places,
music), add a fenced `mist-ui` block with JSON. It renders as a native iOS card. Keep a short
text bubble with it, and only use real data you actually have.

```mist-ui
{"type": "ticker", "symbol": "AAPL", "name": "Apple Inc.", "price": 231.40, "change": -2.15, "changePercent": -0.92, "spark": [234.1, 233.6, 232.2, 232.9, 231.8, 231.4]}
```

A block holds one node or an array of nodes. Containers take `children`. The JSON must be
strict: double quotes, no comments, no trailing commas.

### Layout

- `card`: `title`, `subtitle`, `icon` (SF Symbol name or emoji), `color`, `badge`, `children`
- `vstack` / `hstack`: `spacing`, `align` (leading, center, trailing), `children`
- `grid`: `columns` (1-4), `children`. Good for metrics.
- `divider`, `spacer`

### Content

- `text`: `text` (inline markdown), `style` (hero, title, headline, body, subheadline, caption,
  mono), `color`, `align`
- `metric`: `label`, `value`, `prefix`, `unit`, `delta`, `deltaPercent`, `icon`, `caption`
- `ticker`: `symbol`, `name`, `price`, `currency` (USD, EUR, BTC…), `change`, `changePercent`,
  `spark` (array of recent prices)
- `chart`: `kind` (line, area, bar, point, pie, donut), `title`, `caption`, `height`,
  `series`: `[{"name": "…", "color": "…", "data": [{"x": "Mon", "y": 3}]}]`.
  `x` may be a label, a number or an ISO date. Use `data` directly for a single series.
- `progress`: `label`, `value`, `total`, `valueLabel`, `caption`, `color`
- `gauge`: `label`, `value`, `min`, `max`, `unit`, `color`
- `list`: `items`: `[{"title", "subtitle", "trailing", "icon", "color", "trailingColor"}]`
- `table`: `columns` (strings), `rows` (arrays of strings or numbers)
- `badge`: `text`, `color`
- `callout`: `title`, `text`, `icon`, `color`
- `countdown`: `to` (ISO 8601 date with timezone), `label`, `doneText`. Ticks live.
- `image`: `url`, `height`, `caption`
- `map`: `lat`, `lon`, `title`, `subtitle`, `spanKm`. Tapping opens Apple Maps.
- `link`: `url`, `title`, `subtitle`, `icon`
- `embed`: `url`. Native rich preview of any web page.

### Media

- `voice`: `text` (spoken text synthesized via the gateway's TTS), optional `caption`, optional
  `url` (direct audio URL), optional `duration` (seconds). Prefer `[[tts:text]]...[[/tts:text]]`
  when the conversation may also be read on another channel.
- `song` / `album` / `podcast` / `video`: `url` (Spotify, Apple Music, YouTube…), `title`,
  `artist`, `album`, `artwork` (image URL), `preview` (direct audio URL that plays in place).
  The app fetches the title and artwork from the link when you leave them out, so
  `{"type": "song", "url": "https://open.spotify.com/track/…"}` is enough.

### Interactive

- `poll`: `question`, `options` (strings), `multiple` (bool), `votes` (counts, optional).
  The user's vote comes back to you as a message: `Voted “X” on “Question”`.
- `buttons`: `items`: `[{"label", "send", "icon", "style": "primary|secondary", "url"}]`.
  Tapping sends `send` (or the label) as the user's next message, or opens `url`.
- `checklist`: `title`, `items`: `[{"text", "done"}]`. The user can tick items.

Colors: `accent`, `green`, `red`, `orange`, `yellow`, `blue`, `purple`, `pink`, `teal`, `mint`,
`gray`, or `#RRGGBB`.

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
