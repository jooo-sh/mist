#if DEBUG
import SwiftUI

/// Debug-only: launch with `-componentGallery` to render sample component replies locally.
struct ComponentGallery: View {
    static var enabled: Bool { CommandLine.arguments.contains("-componentGallery") }

    private let sample = #"""
    here's how things look today [[react:👀]]

    [[tts:text]]hey, just wanted to send you a quick voice note to say everything is looking super clean today[[/tts:text]]

    ```mist-ui
    {"type": "ticker", "symbol": "AAPL", "name": "Apple Inc.", "price": 231.40, "change": -2.15, "changePercent": -0.92, "spark": [234.1, 233.6, 232.2, 232.9, 231.8, 231.4]}
    ```

    ```mist-ui
    {"type": "card", "title": "December budget", "icon": "creditcard", "children": [
      {"type": "grid", "columns": 2, "children": [
        {"type": "metric", "label": "Spent", "value": 1240.5, "prefix": "$"},
        {"type": "metric", "label": "vs. November", "value": -86.2, "prefix": "$", "deltaPercent": -6.5}
      ]},
      {"type": "progress", "label": "Of monthly budget", "value": 1240.5, "total": 1600, "color": "orange"},
      {"type": "buttons", "items": [{"label": "Break it down", "send": "break down my spending by category"}, {"label": "Later", "style": "secondary"}]}
    ]}
    ```

    ```mist-ui
    {"type": "chart", "kind": "area", "title": "Steps this week", "data": [{"x": "Mon", "y": 6200}, {"x": "Tue", "y": 8100}, {"x": "Wed", "y": 4300}, {"x": "Thu", "y": 9900}, {"x": "Fri", "y": 7600}]}
    ```

    ```mist-ui
    {"type": "poll", "question": "Dinner tonight?", "options": ["Thai", "Pizza", "Cook at home"]}
    ```

    ```mist-ui
    {"type": "song", "url": "https://open.spotify.com/track/4PTG3Z6ehGkBFwjybzWkR8", "title": "Never Gonna Give You Up", "artist": "Rick Astley"}
    ```

    ```mist-ui
    [{"type": "countdown", "label": "New year", "to": "2027-01-01T00:00:00Z"},
     {"type": "checklist", "title": "Today", "items": [{"text": "Pay rent", "done": true}, {"text": "Gym"}, {"text": "Book flights"}]}]
    ```

    ```mist-ui
    {"type": "map", "lat": 37.7955, "lon": -122.3937, "title": "Ferry Building", "subtitle": "San Francisco · 12 min walk"}
    ```
    """#

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ReplyContent(text: MessageText.cleanAssistant(sample).0)
            }
            .padding(16)
            .padding(.top, 50)
        }
        .background(Theme.background.ignoresSafeArea())
    }
}
#endif
