# TOS Visual Design Specification

**Purpose:** This document defines the visual language, UI layout, animation system, and multi-sensory feedback model for **TOS** (**Terminal On Steroids**). It is the authoritative reference for how TOS looks, sounds, and feels. For system structure and IPC contracts, refer to the Architecture Specification.

**Version:** 0.1.4

> **Spec 0.1.4 — 2026-12-19:** Adds §5.6 (the slim prompt layer and the extra-keys layer, with keyboard-aware docking) and §5.7 (chip-flow motion: rows-only streams sliding in from the edges, uniform spacing, portion-wise vanishing into the centre overlap, mirrored right side, infinite-loop drag). Decided by Timothy 2026-12-19 from tappable mockups iterated on his phone; the app-drawer chip motion is rejected. Search, AI and voice remain future goals parked with their providers — the slim prompt is the present definition and evolves when they revive. Open items are marked TBD in §5.7. §5.7 also records the approved prototype's exact geometry parameters, and the prototype itself is kept at `docs/prototypes/tos-chip-flow-prototype.html` as the reference mockup. The 0.1.3 text is preserved in git history.

> **Spec 0.1.1 — 2026-11-17:** Carried forward from 0.1.0; the 0.1.1 revision defines the chip system as a logical dynamic user experience and lives in the [Architecture Specification](./architecture.md) (front note, §7.7) and the [Feature Specifications](./features.md) (§1). The 0.1.0 text is preserved in git history.
> **Spec 0.1.2 — 2026-11-21:** Carried forward from 0.1.1; the 0.1.2 revision makes the chip system dynamic against in-progress typing (type-ahead filtering, the panel's dotfiles switch) and sets the face terminal rendering requirement (canvas, not DOM). It lives in the [Architecture Specification](./architecture.md) (Spec 0.1.2 note). The 0.1.1 text is preserved in git history.
> **Spec 0.1.3 — 2026-11-22:** Adds §5, defining the ambient terminal plane for the three-surface face (now four surfaces, §5.6): the perspective (vanishing-point) rendering of the background terminal, the wallpaper layering and legibility rules, the chip panels' overlap zone, and the focus/dismiss fade timings. The perspective treatment is the Cinematic Triangular treatment (see the [Ecosystem Specification](./ecosystem.md) §1.5), defined here as the background terminal's goal-state rendering. §5.5 records the design-language decision: LCARS is an influence and a possible future theme, not the product's identity or default skin. The 0.1.2 text is preserved in git history.

> **Direction update — 2026-11-15:** TOS is being refocused as an ambient layer inside a host desktop (see the [Architecture Specification](./architecture.md), Direction Update). This document becomes **more** central, not less: the zoom/slide motion language and visual hierarchy defined here are the core of the background terminal, chips overlay, and prompt overlay. Apply it to those three surfaces first. See [Scope Split](../decisions/2026-11-15-scope-split.md) and [Roadmap](../roadmap.md).

---

## Table of Contents

1. [Priority-Weighted Visual Indicators](#1-priority-weighted-visual-indicators)
2. [Tactical Mini-Map](#2-tactical-mini-map)
3. [Auditory and Haptic Interface](#3-auditory-and-haptic-interface)
4. [Accessibility](#4-accessibility)
5. [The Ambient Terminal Plane](#5-the-ambient-terminal-plane)

---

## 1. Priority-Weighted Visual Indicators

Non-intrusive indicators convey relative importance without altering size or position.

### 1.1 Indicator Types

| Type | Description |
|---|---|
| **Border Chips** | Small coloured notches along tile border; number reflects priority level (1–5). |
| **Chevrons** | Arrows; pulsing indicates pending notification or critical status. |
| **Glow / Luminance** | Subtle inner/outer glow; intensity varies with priority. |
| **Status Dots** | Small coloured circles (blue=normal, yellow=caution, red=critical). |

**Color Shifts by Urgency:** Subtle accents at Level 1; dominant hazard colors (Orange/Red) at Level 4. Critical alerts may gently pulse their border opacity. High-priority visual changes trigger synchronized UI sounds or haptic pulses on Android/XR.

### 1.2 Priority Scoring & Configuration

Weighted factors (user-configurable):
- Recency of focus (40%)
- Frequency of use (20%)
- Activity level (CPU, memory, I/O) (15%)
- Notification priority (10%)
- Collaboration focus (10%)
- AI suggestion (5%)
- User pinning (override)
- Sector-specific rules

**Configuration:** Master toggle, colour per factor, sensitivity, per-factor visibility, hover tooltips.

### 1.3 Behaviour by Depth

- Level 1: Sector tiles show aggregate priority.
- Level 2: Application tiles show individual priority; chip regions use indicators.
- Level 3: Bezel may show priority chevron/glow; split viewport borders.
- Level 4: Inspection panels show inspected surface's priority and sibling mini-map.

---

## 2. Tactical Mini-Map

Ephemeral overlay providing spatial awareness.

### 2.1 Passive & Active States

- **Passive:** Semi-transparent, input passes through.
- **Active:** Activated by hover (dwell), keyboard (`Ctrl+M`), modifier+click, double-tap, voice. Captures input; shows close button.

### 2.2 Content by Depth

- Level 1: All sectors as miniature tiles.
- Level 2: Current sector with hubs, active hub highlighted.
- Level 3: Focused app highlighted, other viewports shown.
- Level 4: Current surface and siblings.

### 2.3 Monitoring Layer (Resource Usage)

Optional overlay (toggle) showing live resource usage:
- Level 1: Aggregated CPU/memory per sector.
- Level 2: All apps with CPU%, memory%, sparkline.
- Level 3: Detailed stats for focused app + compact for others.
- Throttled to 1–2 Hz.

### 2.4 Bezel Integration (Slot Projection)

The Tactical Mini-Map is docked within a slot in the **Left Bezel Segment**.
- **Docked State:** Occupies the 1.5rem width of the left bezel, showing only high-alert status lines.
- **Projected State:** When activated, it projects a wide glassmorphism overlay into the viewport center without expanding the sidebar.
- **Contextual Anchors:** Clicking tiles within the projected overlay triggers immediate level transitions.

---

## 3. Auditory and Haptic Interface

### 3.1 Three-Layer Audio Model

| Layer | Purpose | Characteristics |
|---|---|---|
| **Ambient** | Atmosphere | Continuous, depth-varying background. |
| **Tactical** | Action confirmation | Discrete earcons for zoom, commands, notifications, alerts, collaboration. |
| **Voice** | Speech synthesis | TTS for announcements, screen reader, AI responses. |

Each layer has independent volume and enable/disable.

### 3.2 Context Adaptation (Green/Yellow/Red Alerts)

- **Green:** Normal.
- **Yellow:** Ambient shifts urgent, tactical adds periodic pulse, voice more verbose.
- **Red:** Ambient replaced by repeating tone; tactical suppresses non-critical earcons; voice prioritises critical messages.

### 3.3 Spatial Audio (VR/AR)

Sounds positioned in 3D space. Notifications from the left sector sound left.

### 3.4 Haptic Feedback Taxonomy

| Event | Pattern |
|---|---|
| `zoom_in` | Ascending pulses |
| `select` | Quick click |
| `dangerous_command` | Sharp, insistent buzz |
| `red_alert` | Pulsing, escalating |

Scrolling the Cinematic Triangular terminal triggers subtle haptic detents. Spatial haptics in VR/AR (directional).

### 3.5 Theming & Configuration

- Audio themes (`.tos-audio`) installable via Marketplace (see Ecosystem Specification).
- Applications can contribute custom sounds.
- Configuration: master volume, per-category toggles, test patterns, hearing-impaired mode (route tactical to haptics).

---

## 4. Accessibility

### 4.1 Visual

- High-contrast themes, font scaling, colourblind filters.
- Screen reader support (AT-SPI/Orca on Linux, TalkBack on Android).
- Braille display support.
- Focus indicators (thick border, optional haptic/auditory).
- **High-Visibility Mode:** Forced thick borders, monochromatic glassmorphism for better contrast, increased font sizes.
- **Screen Reader Bridge:** Every UI element publishes a semantic role (button, line, chip) to the platform's accessibility bridge (AT-SPI / TalkBack).

### 4.2 Auditory

- Screen reader via Voice layer.
- Earcons for navigation and feedback.
- Voice notifications (TTS) with adjustable verbosity.

### 4.3 Motor

- Switch device support (single/multi-switch scanning, linear/row-column).
- Dwell clicking (gaze/head tracking).
- Sticky keys, slow keys.
- **Voice Confirmation:** Users can confirm commands via speech using a randomized challenge-response system if a tactile prompt is physically impossible.
- Haptic confirmation for actions.
- Customisable input mapping.

### 4.4 Cognitive

- Simplified mode (reduced clutter, larger elements, limited features).
- Built-in tutorials (eval-help mapping, interactive guides).
- Consistent spatial model (four levels, context-aware modes).

### 4.5 Profiles & Platform Integration

- Central Accessibility panel with profiles (save/load/export).
- Per-sector overrides.
- Integration with platform accessibility services (AT-SPI, TalkBack, Switch Access).

---

## 5. The Ambient Terminal Plane

How the background terminal of the face (terminal, chips,
prompt, and the extra-keys layer of §5.6) is rendered and how it moves. This section defines
the visual treatment only: the terminal's content and behaviour
stay those of a completely normal terminal, and nothing here
changes what the terminal is — only how the background surface
presents it.

### 5.1 The perspective plane

At rest, the background terminal renders as a plane in
perspective — the Cinematic Triangular treatment (Ecosystem
Specification §1.5). For this surface the perspective rendering
is the goal state, not an option: the background terminal's
goal is cinematic, and a flat rectangular rendering of it is a
transitional form of the young slice, not an alternative goal:

- Output is anchored at the **bottom** of the screen. The newest
  lines sit at full size and full legibility — this is the
  **readable portion**, and it reads exactly like a normal
  terminal.
- History recedes from the readable portion toward a **vanishing
  point** in the upper part of the screen, each line scaling down
  and fading as it ages, until the oldest visible history is
  ambience rather than text.
- Scrolling is travel along the plane: history pulled back toward
  the viewer grows and sharpens as it re-enters the readable
  portion.

### 5.2 Layering and legibility

- A traditional desktop background (the user's wallpaper) sits
  behind everything. The host desktop keeps ownership of it; the
  face does not replace it.
- The terminal plane is translucent over that background — its
  opacity lets the background ghost through the receding region.
- Terminal text is rendered at high contrast against whatever is
  behind it, so the text stands out and the readable portion is
  never hard to read.

### 5.3 Chips over the plane

The dual-sided chip panels flank the plane and may **overlap the
edges of the receding region** — across nearly the top
three-quarters of the screen, the plane carries only distant
history, and the chips take precedence there. The readable
portion is never overlapped: where the terminal is meant to be
read, nothing sits on top of it.

### 5.4 Focus and dismiss motion

The surfaces have two visual states — **ambient** (at rest:
perspective plane, surfaces softened) and **focused** (full
visibility).

- Pulling focus to the terminal fades the readable portion and
  the chips **into full visibility over 400 ms**.
- Dismissing focus fades them **back to ambient over 300 ms** —
  dismissal is deliberately quicker than arrival.

### 5.5 The design language

The primary goal governs every visual choice: a terminal on
steroids that lowers the bar for terminal use and brings it to
every device in a coherent, dynamic, and elegant way. User
experience comes first; no visual identity outranks it.

LCARS informed this design's perspective — its clean,
functional, glanceable qualities are an influence the design
keeps. But LCARS is not the product's identity and not its
default skin, and it must never hinder the primary goal. The
face's built-in look is its own. The end look is themeable:
theme modules (Ecosystem Specification §1.8) may restyle the
surfaces, and an LCARS theme is a legitimate future module —
one theme among others, arriving with the theme system, not
before it.

### 5.6 The prompt and extra-keys layers

Below the plane sit two further layers, each knowing only its
own region. Neither is docked to the terminal. With the
terminal and chips, the face has four surfaces.

**The prompt layer** is slim: one command field, a submit
control, and dismissal — nothing else, and nothing below it.
It promises only what is live. Modes whose providers are
parked (search, AI) and voice input are future goals, not
represented in it — no mode selector, no mic/sparkle/slash
controls, no placeholder text naming them, no indicator hints
beneath it — until a provider revives and the definition grows
to match. The prompt summons and dismisses with the §5.4
motion (400 ms in, 300 ms out).

**The extra-keys layer** carries the keys touchscreen
keyboards lack, as one horizontally sliding row with uniform
spacing; overflow slides off screen. The first twelve are
fixed — ESC, TAB, CTRL, ALT, the arrows, HOME, END, PGUP,
PGDN — followed in order of need by punctuation
(`| ~ / - _ $ & ; : ' " < > [ ] { } ( ) = * \ ` ! ? # % ^ + , .`),
then F1–F12, INS and DEL, slid into view when wanted. CTRL
and ALT latch: one tap arms the next key as a chord, a double
tap locks, a further tap releases. Keys are tappable controls
that send raw key events to the Brain for encoding
(Architecture §26.3 — no pre-brain parsing); they act on the
terminal, never on the prompt — ESC reaches the terminal and
does not dismiss the prompt. Punctuation keys type into the
prompt, or send as chords under a latched modifier. What a
punctuation key does while the prompt is dismissed is TBD.

**Placement follows the virtual keyboard.** When it is open,
the extra keys dock directly above it with the prompt above
them, so thumbs never leave the keyboard zone. When it is
closed, the cluster rests at the bottom of the screen with the
keys above the prompt. The face detects the keyboard from the
platform's own inset reporting (Android `viewInsets`, browser
`visualViewport`; desktop assumes a physical keyboard and the
compositor's text-input handling); the layers ride its motion
rather than jumping. Whether extra keys show on a desktop
with a physical keyboard is TBD.

### 5.7 Chip-flow motion

How chips populate into and out of the screen. Population
source and generations are Architecture §7.7 and unchanged;
this section defines only the motion and regions. It replaces
any paged/app-drawer presentation, which is rejected: chips
slide, like the extra keys.

- **Regions.** Left and right chip regions sit in the upper
  corners, flanking the plane (§5.3). Overflow travels toward
  the centre, where the two regions overlap at the plane's
  vanishing point. The readable portion is never overlapped.
- **Rows only.** No columns. Screen height determines the row
  count; each row is one horizontal stream of chips. How
  region proportions and row count adapt to other screen
  shapes and sizes (XR, ultrawide, portrait phone, small
  windows) is TBD — this section is settled for phone and
  desktop forms and is the starting point for the rest.
- **Slide in from the edge.** Chips enter by sliding in from
  their corner edge — on initial populating, on a new
  generation, and in regular drag motion. The loop wrap
  slides; a chip never pops in or out. Whether entry travels
  as one train (deepest chip first, uniform gap held) or
  issues from the corner in order (gaps compressing while
  filling) is TBD.
- **Uniform spacing.** The gap between chips is uniform, like
  the extra-keys row, including across the loop wrap. A chip's
  label stays fixed inside its pill through the whole travel.
- **Infinite-loop drag.** A drag starting in a primary region
  (not the overflow) moves that side's chips into and out of
  the visible zone in an infinite loop. The two sides are
  independent. Drags do not start in the overflow region.
- **Mirrored right side.** The right region mirrors the left's
  behaviour — flow and drag direction — not its content.
- **Portion-wise vanishing.** Only the part of a chip inside
  the overflow region fades; a chip is fully evaporated by the
  region overlap at the centre. There is no gradient wash over
  the region, no slice line at its edge, and no whole-chip
  fade: a long chip dissolves progressively from its leading
  edge while the portion still in the primary region stays
  fully solid.
- **Generation transition TBD.** Whether a new generation
  pushes the old set into the vanishing point as the new set
  issues from the corner, or replaces it at the source, is not
  yet decided; both were mocked up.

**Content per side** is Architecture §7.3: the left region is
context and options (directory entries, pinned paths, file
targets — slowly changing), the right region is the priority
stack and actions (the current context's actions, newest chip
set in front). This section governs only how those chips move.

#### §5.7.1 Settled starting geometry (prototype parameters)

The numbers below are taken verbatim from the approved
reference prototype (`docs/prototypes/tos-chip-flow-prototype.html`,
2026-12-19). They are the settled starting geometry for phone
and desktop forms; how they adapt to other screen shapes and
sizes (XR, ultrawide, portrait, small windows) remains TBD.
Percentages are of the face's own width/height unless stated;
pixel values are CSS pixels at the prototype's scale and are
the contract the two renderers share until the 2a contract
extraction restates them as design tokens.

| Parameter | Value |
| --- | --- |
| Chip region size | 56% of face width × 46% of face height, top edge at 2% of face height, flush to its corner edge; the two regions overlap across the centre 12% of face width |
| Primary region (drag may start) | Corner-side 55% of region width |
| Overflow / vanishing | A chip begins dissolving when its leading edge passes 50% of region width and is fully evaporated at 84% of region width; the mask is linear across that span, portion-wise |
| Tap target | A chip accepts taps while its vanishing progress is ≤ 0.6 |
| Rows | `max(2, floor(region height / 40px))`; chips distributed round-robin across rows; first row top offset 8px, row pitch 40px |
| Chip pill | Height ≈29px (7px vertical padding, 12.5px semibold label), width = label text width + 26px, fully rounded (999px radius), 1px border |
| Chip gap | 8px uniform, including across the loop wrap; each row's loop span is the sum of chip widths + gaps |
| Slide-in | 1150 ms, cubic ease-out (`1 − (1 − p)³`); the whole stream travels as one train from fully off-edge (shift = longest row span + 16px), uniform gap held |
| Drag | 1:1 with the pointer; >4px movement counts as a drag, not a tap; grabbing mid-slide-in catches the stream where it is |
| Momentum | Release velocity decays ×0.94 per frame until ≤0.05 px/frame; the loop wraps seamlessly (a ghost copy renders one span behind) |
| Plane (context) | Plane wrap inset 7% each side, top at 5%, height 56% of face height; top edge 28% of bottom width (clip 36%→64% at top, full width at bottom) |
| Prompt/keys cluster (context) | Width `min(680px, 96%)`, bottom offset 3%; keys min 44×36px, 5px gap, 10px radius; prompt fully rounded, 36px field, 40px submit |

The prototype's zone outlines, source-dot styling, generation
toggle and log line are scaffolding, not product UI. Its
generation-push animation (old set translating 40% of region
width inward over 700 ms ease-in while scaling to 0.45 and
blurring out) is one of the two TBD generation options, not a
settled parameter.

![TOS ambient desktop concept art](../prototypes/tos-ambient-desktop-concept.svg)

*Concept art, approved by Timothy 2026-12-20: the ambient
desktop assembled — perspective plane, five chip rows per side
streaming over the plane's top and dissolving portion-wise
toward the centre, extra-keys row, slim prompt. Illustrative,
not normative: where the image and §5.7.1 disagree, the
parameters govern. (Kept as an SVG embedding the raster
because the push route is text-only.)*
