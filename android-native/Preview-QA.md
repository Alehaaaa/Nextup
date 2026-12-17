# Preview acceptance and next gates

## Fast device pass
1. Phone: launch, switch between Home, Discover and Search; query “Orbit”, enter Low Orbit, bookmark, back out. No network permission prompt or provider call.
2. Phone with TalkBack: verify the active nav tab, one title announcement per card, remaining time and saved state. Bookmark is available via each tile’s accessibility actions and as a separate action on the hero. At large font, details and the title rails stay scrollable.
3. Android TV: launch from Apps. The Spotlight Play action should receive initial focus. Inside the Spotlight buttons, Left/Right moves focus between the actions. Left from Play goes to the previous title; Right from Details goes to the next. The centered dots never take D-pad focus. Use Up/Down to leave Spotlight and verify the standalone Search icon at the far right. Enter a title, change its bookmark, Back to the route; test restoring the focus on the same title. Try search with D-pad and TV IME. No touch or long-press is required.
4. TV contrast/focus: screenshot and inspect on a physical remote-controlled TV. With TalkBack enabled, focus is spoken in logical order. Confirm no labels are clipped and focused control differs from the selected page.
5. Keep app logs and screenshot fixture data free of real invite strings or credentials.

## Screenshot verification

`bash run-capture.sh` renders the actual Compose hierarchy at phone and TV sizes with Robolectric native graphics. The fixture uses bundled, fictional artwork and invokes the Details action on both variants. It checks that ratings sit above the synopsis, the Details title moves up, Play keeps its height, and Episodes follow within 30 dp. A TV fixture sends directional key events through the actual Spotlight focus chain. It also verifies left-aligned TV titles centered vertically against the backdrop, one-line TV metadata, close two-line phone metadata and a centered Back icon that clears the Details title. Physical input, TalkBack and playback are not covered.

## Before a playable Android trial can ship
- Integrate and instrument libmpv for physical phone and TV; use a safe A/V fixture, including audio language, subtitles and D-pad seek/exit focus. Ship no unverified native binaries.
- Connect read-only TMDB catalog, Details and episode data and an explicit real source flow.
- Wire verified trial receipt persistence, a secure activation transport and an authoritative non-resettable expiry. Perform a credential-flow and release scrub before using live accounts.
- Confirm exact position resume after app restart. Then start Android/Swift interoperability fixtures and one disposable profile test.
