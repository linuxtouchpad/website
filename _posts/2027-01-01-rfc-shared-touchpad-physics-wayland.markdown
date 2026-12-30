---
layout: post
title: "RFC: A shared touchpad physics layer for Wayland compositors"
date: 2027-01-01 09:00:00 -0700
categories: libtouchpadphysics rfc
---

<p class="post-disclosure">By <a href="https://github.com/canadaduane">Duane Johnson</a> &middot; Written by a human in 3.5 hours, with AI assistance.</p>

Touchpad support on Linux has come a long way over the last decade, yet anyone moving between a MacBook and a Linux Wayland laptop still notices a gap. Two-finger scrolling stutters on some displays, inertial momentum works in one app and disappears in the next, slow cursor movement on common I2C pads steps or sticks, and palm rejection still leans heavily on Disable While Typing.

This post is an RFC to developers of Linux Wayland compositors, `libinput`, and UI toolkits. We outline why those problems persist in the current stack, propose a concrete architectural boundary (a parallel to `libxkbcommon`, but for touchpads), and share a working reference implementation in [`libtouchpadphysics`](https://github.com/linuxtouchpad/libtouchpadphysics) running today in `cosmic-comp`.

Before this architecture settles, we want support and critique from other maintainers. Is this the right shape of a solution, does it solve the real pain points in your compositor or toolkit, and what considerations are we missing? Please leave feedback on our [RFC discussion thread](https://github.com/linuxtouchpad/discussion/discussions/14).

<div style="margin: 1.5rem 0; text-align: center;">
  <img src="{{ '/assets/images/wayland-touchpad-physics-stack.svg' | relative_url }}" alt="Diagram of the proposed Wayland touchpad stack showing libtouchpadphysics beside libinput inside the Wayland compositor" style="max-width: 100%; height: auto;">
</div>

## 1. The problem in the Wayland touchpad stack

These problems come from an ownership gap in the input stack. Touchpad interaction splits across three distinct kinds of work, and no existing layer has all the information needed to own the middle one.

### Why UI toolkits can't unify input physics

Linux input discussions often conclude that smooth scrolling and kinetic inertia belong in each toolkit (GTK, Qt, Iced, Gecko, Blink, GPUI). That is true for **content-aware scroll physics**, where only the application knows the document layout:

- **Elastic rubber-banding** at document or container edges.
- **Nested scroll chaining**, handing leftover momentum from a sidebar to an outer page.
- **Snap points and pagination**, predicting where a flick should land against CSS `scroll-snap` or page boundaries.
- **Semantic gestures**, deciding between scrolling text, panning a canvas, or scrubbing a timeline.

Toolkits can't own **hardware and ergonomic physics** for three concrete reasons:

1. **Toolkits never see raw contacts.** Wayland clients receive processed `wl_pointer` deltas, never `ABS_MT_*` coordinates, pad dimensions, edge zones, finger spans, or clickpad switches. Without raw contact state, toolkits can't handle palm rejection, tap-to-click, direction-reversal cushion, coarse-sensor smoothing, or pointer acceleration, and they can't even tell when a finger rests still on the pad to brake a scrolling glide without extra protocol extensions like `pointer-gesture-hold` (added in [`libinput 1.19`](https://who-t.blogspot.com/2021/07/libinput-and-hold-gestures.html) after earlier [`wayland-devel` discussions](https://lists.freedesktop.org/archives/wayland-devel/2017-January/032732.html) on stopping kinetic scroll on touchdown).
2. **Toolkits can't pace raw sensors to display VBlank.** An asynchronous `141 Hz` touchpad feeding a `59.94 Hz` display produces visible frame-to-frame beat stutter unless raw contacts are resampled onto the display clock before scroll deltas are emitted.
3. **Per-toolkit inertia fragments the desktop experience.** Because Wayland stops at `wl_pointer::axis_stop`, toolkits that implement their own kinetic scrolling (GTK, Qt, Gecko, Iced) diverge in velocity windows, friction curves, and stop thresholds, while other runtimes (Chromium and Electron on Ozone Wayland, GPUI, SDL, JetBrains, and most Wayland terminals) either omit kinetic scrolling or behave inconsistently.

### Why libinput doesn't solve this

`libinput` is the workhorse of Linux input unification, and its maintainers explicitly decline kinetic scrolling in the [libinput FAQ ("Kinetic scrolling does not work")](https://wayland.freedesktop.org/libinput/doc/latest/faqs.html#kinetic-scrolling-does-not-work), the [scrolling documentation](https://wayland.freedesktop.org/libinput/doc/latest/scrolling.html), and Peter Hutterer's post on [libinput scroll sources](https://who-t.blogspot.com/2015/03/libinput-scroll-sources.html). Instead, `libinput` reports a scroll source (`finger`, `wheel`, or `continuous`) and a terminating event on lift-off so callers can handle kinetic motion higher up the stack, for sound architectural reasons:

- **Window focus and cursor movement.** As the [libinput FAQ](https://wayland.freedesktop.org/libinput/doc/latest/faqs.html#kinetic-scrolling-does-not-work) notes from the legacy X.Org `synaptics` driver, driver-generated kinetic scroll events keep firing after lift-off with no knowledge of window or widget boundaries, so moving the cursor spills scroll events into a newly focused client. The [scrolling docs](https://wayland.freedesktop.org/libinput/doc/latest/scrolling.html) therefore require callers to cancel kinetic scrolling when the pointer leaves the current widget.
- **Key and modifier conflicts.** The same [FAQ](https://wayland.freedesktop.org/libinput/doc/latest/faqs.html#kinetic-scrolling-does-not-work) and [scrolling docs](https://wayland.freedesktop.org/libinput/doc/latest/scrolling.html) call out the classic `Ctrl`-plus-inertia bug (see also [KDE Bug 403285](https://bugs.kde.org/show_bug.cgi?id=403285)), where pressing a modifier key during driver-generated coasting triggers unintended zoom. While `libinput` inspects raw physical keyboard scancodes (`KEY_*`) for [Disable While Typing](https://wayland.freedesktop.org/libinput/doc/latest/palm-detection.html), it is a hardware abstraction layer and doesn't own effective XKB modifier state (`libxkbcommon` runs in the compositor). It can't see remapped keys such as `Caps Lock` as `Ctrl`, latched or sticky modifiers, or virtual keyboards.
- **No display VBlank clock.** Because `libinput` is intentionally decoupled from display output and DRM/KMS scheduling, it can't resample `141 Hz` touchpad frames or pace momentum ticks onto a `59.94 Hz`, `144 Hz`, or variable refresh rate (VRR) display timeline.

### Why an external uinput daemon isn't enough

If neither UI toolkits nor `libinput` can own this layer, the tempting workaround is a separate userspace daemon--for example, by reading raw touchpad events from `evdev`, computing pointer curves and scroll inertia out of process, and injecting virtual scroll events back into the stack through `uinput` so every compositor gets the behavior for free.

We built and tested two `evdev`-to-`uinput` prototype daemons before committing to compositor integration, and ran into two structural walls[^uinput-experiment]:

- **Missing compositor context and display timing.** An out-of-process daemon still has no window focus or XKB modifier state, and forwarding asynchronous touchpad packets or software momentum timers without locking to the display VBlank produces visible frame stutter.
- **No clean way to send scroll events to apps.** Ideally, a daemon would compute smooth scroll deltas and forward them directly to apps as finger-scroll events (`WL_POINTER_AXIS_SOURCE_FINGER`). But because `uinput` can only emulate hardware devices that `libinput` reads and re-interprets, there is no clean way to pass finished finger-scroll deltas through. Every workaround hits a different dead end:

<div style="margin: 1.5rem 0; text-align: center;">
  <img src="{{ '/assets/images/uinput-scroll-source-dead-ends.svg' | relative_url }}" alt="Comparison showing why virtual uinput mouse wheel, TrackPoint, and fake touchpad devices fail compared to native compositor emission of WL_POINTER_AXIS_SOURCE_FINGER" style="max-width: 100%; height: auto;">
</div>

Only the Wayland compositor has simultaneous access to raw `evdev` contacts, the DRM VBlank clock, window focus, effective XKB modifiers, and native `WL_POINTER_AXIS_SOURCE_FINGER` emission.

### Two hardware realities on Linux laptops

Any shared touchpad physics layer also has to handle how real laptop sensors behave:

1. **Coarse I2C resolution and firmware dead zones.** The [Windows Precision Touchpad specification](https://learn.microsoft.com/en-us/windows-hardware/design/component-guidelines/touchpad-windows-precision-touchpad-collection) sets a minimum of `300 DPI` (`~11.8 counts/mm`), so many PC I2C touchpads report `12 counts/mm` instead of a MacBook's `~100 counts/mm`[^coarse-res]. Controllers like the `PIXA3854` also swallow roughly `0.40 mm` of initial movement in firmware before reporting any finger motion ([docs/hardware-assist.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/hardware-assist.md)). When software stacks its own start thresholds or [jitter hysteresis](https://wayland.freedesktop.org/libinput/doc/latest/touchpad-jitter.html) on top, scrolling takes too much travel to wake up and slow motion feels stepped or laggy.
2. **Lowest-common-denominator `evdev` streams force Disable While Typing.** Many capable I2C pads expose only `(x, y)` finger coordinates and a late binary firmware palm flag over `evdev`, omitting contact size, pressure, shape, and orientation. With only position data, a brief `6` to `44 ms` palm or thumb-heel graze while typing looks identical to an intentional tap. That leaves very little to go on for flagging accidental touches and forces [Disable While Typing]({% link _posts/2022-05-07-disable-while-typing.markdown %}) as a workaround, breaking simultaneous keyboard and touchpad use in games and canvas apps.

## 2. Proposed architecture: what compositors integrate

Wayland already uses this pattern for keyboards. Every major compositor links both `libinput` and `libxkbcommon`. `libinput` handles hardware devices and emits raw keycodes. `libxkbcommon` is a small shared C library inside the compositor that turns those keycodes into keymaps and modifier state without opening devices or running an event loop. Compositors share one implementation, and users get the same keyboard layouts and remappings across every app.

We propose the same split for touchpads. `libtouchpadphysics` sits inside the Wayland compositor **alongside** `libinput`. It doesn't open devices or spawn threads. It takes raw touchpad contacts plus the compositor's own VBlank, focus, and XKB modifier state, and gives every app the same pointer feel, smooth scrolling, inertia, and gestures.

- **Minimal boundary with `libinput`.** The compositor claims only the touchpad `evdev` fd for `libtouchpadphysics`. Mice, keyboards, trackpoints, drawing tablets, and optional pad size or quirks metadata remain on `libinput`. We intentionally scoped this to touchpads alone to keep compositor integration small and focus on the sharpest, most tightly coupled pain point (raw multitouch contacts, palm rejection, and VSync-paced inertia).
- **Zero-syscall MIT-licensed C11 core with bundled Rust crates.** The core library (`libtouchpadphysics.so`) is strict C11 linking only `libm`, doesn't open devices, spawn threads, or run an event loop, and verifies zero OS syscalls in its test suite. We chose C11 because the Wayland ecosystem spans Rust/Cargo (`cosmic-comp`, `niri`), C/Meson (`mutter`, `wlroots`, `libinput`), and C++/CMake (`kwin`, `Hyprland`). A C11 core doesn't force a Rust toolchain onto C and C++ compositors while still shipping safe Rust crates (`touchpadphysics` and `touchpadphysics-hardware`) with no extra system dependencies, compiling the C11 sources via `cc`.
- **Push input in, tick once per VBlank.** Integration follows a synchronous "events in, events out" model. As hardware packets arrive (`SYN_REPORT`), the compositor pushes finger positions (using its own `evdev` parser or our bundled helper) along with any physical button transitions, focus changes, or XKB modifier updates. Once per output VBlank, right before `wl_surface::frame` callbacks, it calls `tpp_tick_vsync()` to resample buffered contacts onto the display clock, advance inertia, and get back a batch of Wayland-ready events (pointer motion, `WL_POINTER_AXIS_SOURCE_FINGER` scroll deltas, and gestures). Physical clicks and focus/modifier cancels return events right away without waiting for VBlank.
- **Escaping the lowest-common-denominator trap (`libtouchpadphysics-hardware`).** Every touchpad gets a solid baseline from standard `evdev`, while capable hardware can go further and match macOS where the sensor supports it. Because vendor HID I/O doesn't belong in a zero-syscall core, `libtouchpadphysics-hardware` sits beside it as a shared userland registry of per-model drivers that pull richer sensor data (contact shape, pressure, and measured firmware dead zones) when the kernel only reports `(x, y)`. It passes plain data structs into the core library, falls back cleanly to standard `evdev` on unsupported pads, and isn't needed when a kernel driver already exposes contact geometry natively.

## 3. What users get (and our working proof of concept)

To verify this architecture against real hardware and real apps rather than leaving it on paper, we integrated `libtouchpadphysics` into the `touchpadphysics` branch of [canadaduane/cosmic-comp](https://github.com/canadaduane/cosmic-comp/tree/touchpadphysics). It is a 3-commit opt-in integration gated behind `COSMIC_TOUCHPAD_ENGINE=tpp`, leaving stock `libinput` untouched by default.

Here is what users get on a compositor backed by `libtouchpadphysics`:

- **VSync-paced smooth scrolling and focus-safe inertia across every app.** Active scrolling and inertial coasting are resampled onto the display VBlank and emitted as standard `WL_POINTER_AXIS_SOURCE_FINGER` plus per-axis `axis_stop` events. Changing window focus, holding `Ctrl`, `Alt`, or `Super`, or resting a finger mid-glide stops momentum right away. In live KMS testing on a Framework 13 laptop (`141.2 Hz` touchpad on a `60 Hz` display), `92.9%` of display frames received one clean scroll update per frame (compared to under `10%` without VSync resampling), with smooth 2D panning reversals down to `0.098 px` and `1:1` scrolling across Firefox, Zed, and WezTerm ([measurements in docs/rationale.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/rationale.md#finding-c-live-cosmic-comp-kms-verification-of-wl_pointer_axis_source_finger)).
- **Clean-room macOS-calibrated pointer and scroll curves.** Modeled from black-box macOS multitouch telemetry sessions with zero proprietary code or binaries inspected, the model measures about `0.1%` active scroll and pointer scale error and stays rate-independent across `40` to `240 Hz` sensors and `60` to `240 Hz` or VRR displays ([trace-replay harness](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/tools/replay_traces.py) and [rate-independence tests](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/tests/test_physics_model.c)).
- **Faster wake-up from standstill and smooth slow motion on coarse I2C pads.** Start thresholds are defined in physical millimeters so one configuration feels consistent across touchpads. When a controller has a known firmware dead zone, the engine subtracts that distance instead of stacking both dead zones, so scrolling and pointer motion wake up sooner from standstill. On coarse `12 counts/mm` sensors, the engine also runs a per-contact smoother to remove low-resolution stepping and fingertip friction jitter, and leaves `100 counts/mm` trackpads completely untouched.
- **Capacitive palm rejection without Disable While Typing.** On supported hardware (currently the PixArt `PIXA3854`[^pixart-udev]), the engine reads the raw capacitance heatmap over `hidraw` on demand only when an unverified contact lands, keeping idle I2C traffic at zero[^i2c-polling]. It measures real contact shape and pressure from the heatmap and cancels accidental typing grazes before a click fires. Replaying three everyday work sessions caught `7/7` accidental palm and thumb-heel typing clicks and `8/8` firmware-flagged palms, with `0/24` intentional tap false positives and `0/139` single-finger pointer false positives, making Disable While Typing unnecessary on supported pads ([results in docs/hardware-assist.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/hardware-assist.md#measured-results-on-framework-13-pixart-pixa3854-093a0274)).
- **Optional hi-dpi unlock (`12 cpi` to `96 cpi`).** On Framework 13 running Linux `6.12+`, an optional [HID-BPF package](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/contrib/hid-bpf/pixart-pixa3854-hires/README.md) unlocks the `PIXA3854`'s native `96 counts/mm` (`8x`) resolution system-wide with zero extra I2C traffic. Once `evdev` reports `96 counts/mm`, the software coarse-sensor smoother turns off automatically while capacitance palm assist and firmware dead-zone compensation continue working.
- **Three- and four-finger drag, two-finger pinch and rotate, and full desktop settings parity.** Supports macOS-style 3-finger or 4-finger drag (so you can lift and reposition your fingers mid-drag, or press down to hand off to a physical click), 2-finger pinch/zoom/rotate, 3- and 4-finger swipes, adaptive and flat acceleration, tap-to-click, tap-and-drag, timeout and sticky drag-lock, clickfinger and software button areas, left-handed mode, middle-button emulation, right-edge scroll, natural scrolling, and disable-on-external-mouse.

### Try it or inspect the design

```bash
git clone --branch touchpadphysics https://github.com/canadaduane/cosmic-comp.git
cd cosmic-comp
cargo build --release
```

Test from a spare TTY (such as `Ctrl+Alt+F3`) without replacing your installed compositor:

```bash
COSMIC_TOUCHPAD_ENGINE=tpp ./target/release/cosmic-comp -- cosmic-term
```

Pass `COSMIC_TOUCHPAD_MULTIFINGER_DRAG=3` (or `4`) to test multi-finger drag. Full design docs live in the repository:

- [docs/rationale.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/rationale.md): empirical `uinput`, `axis_source`, and I2C findings
- [docs/foundation.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/foundation.md): architecture, C11 API contract, and compositor integration guide
- [docs/hardware-assist.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/hardware-assist.md): capacitive heatmap assist, `udev` rule, and adding vendor drivers
- [docs/app-recommendations.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/app-recommendations.md): current Chromium, Electron, and Firefox flags for `1:1` compositor pass-through

## 4. Open questions for the Wayland community

Before this API settles, we'd love direct feedback from Wayland compositor, `libinput`, kernel HID, and toolkit maintainers on five questions:

1. **Is running a touchpad physics library beside `libinput` the right boundary?**
   <span class="rfc-tags"><span class="rfc-tag rfc-tag-compositor">Compositors</span> <span class="rfc-tag rfc-tag-libinput">libinput</span></span>
   Does routing touchpads through a shared library inside the compositor fit how your compositor is structured (leaving other devices on `libinput`), or would you draw the boundary differently, such as keeping more inside `libinput` or changing which devices are covered?
2. **Should Wayland standardize an explicit `momentum_phase` event on `wl_pointer`?**
   <span class="rfc-tags"><span class="rfc-tag rfc-tag-wayland">Wayland protocol</span> <span class="rfc-tag rfc-tag-toolkit">Browsers &amp; UI toolkits</span></span>
   Today, stopping compositor inertia mid-glide requires a workaround (a synthetic cancelled `zwp_pointer_gesture_hold_v1`) so Firefox and GTK4 don't launch a second kinetic fling, and browsers still need per-app flags to avoid double scaling ([docs/app-recommendations.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/app-recommendations.md)). Should Wayland expose separate active-scroll and momentum phases (like macOS `scrollPhase` and `momentumPhase`) so compositors and toolkits can coordinate inertia, braking, and rubber-banding cleanly?
3. **Does the "push input in, tick once per VBlank" model fit your compositor's architecture?**
   <span class="rfc-tags"><span class="rfc-tag rfc-tag-compositor">Compositors</span></span>
   Pushing contacts on `SYN_REPORT` and calling `tpp_tick_vsync()` right before `wl_surface::frame` worked cleanly in `cosmic-comp`. Does that model hit friction in threaded input/KMS pipelines (`mutter`, `kwin`, `wlroots`, Smithay) or mixed-refresh and VRR multi-monitor setups?
4. **Where should the line sit between a userland hardware registry and kernel drivers?**
   <span class="rfc-tags"><span class="rfc-tag rfc-tag-kernel">Kernel HID</span> <span class="rfc-tag rfc-tag-kernel">Hardware hackers</span></span>
   Demand-driven `hidraw` reads in `libtouchpadphysics-hardware` recover full contact geometry and pressure today without stalling the touch stream, while HID-BPF unlocks native `96 counts/mm` resolution. Is a shared userland driver registry a practical long-term companion to kernel `hid-multitouch` and HID-BPF, or should more of this contract move into the kernel?
5. **What desktop policies or blind spots are we missing?**
   <span class="rfc-tags"><span class="rfc-tag rfc-tag-desktop">Desktop environments</span> <span class="rfc-tag rfc-tag-compositor">Compositors</span></span>
   Are there real-world compositor or desktop requirements we haven't accounted for yet (for example, tablet-mode disablement, accessibility features, trackpoint-plus-touchpad interactions, or GNOME, KDE, and COSMIC settings conventions)?
{: .rfc-questions}

## Join the discussion

If you maintain a Wayland compositor, work on `libinput` or a UI toolkit, or want to test `libtouchpadphysics` on your own laptop hardware, please share your thoughts on the [RFC discussion thread](https://github.com/linuxtouchpad/discussion/discussions/14). You can also inspect the code at [github.com/linuxtouchpad/libtouchpadphysics](https://github.com/linuxtouchpad/libtouchpadphysics) or find us in `#wayland` on OFTC and [Discord]({{ site.ltp.discord_url }}).

## Footnotes

[^uinput-experiment]: Measured on a Framework 13 running Pop!_OS 24.04 COSMIC (`PIXA3854` `141.2 Hz` I2C touchpad, `libinput 1.25.0`, `59.94 Hz` `eDP-1` display) using a small GTK/Wayland test client (`vsync-watch`) that logs scroll events and pixel deltas per VSync frame. Forwarding raw `141.2 Hz` active-scroll packets and an unaligned `120 Hz` software momentum timer directly into the `59.94 Hz` compositor caused `90.1%` of VSync frames to receive bursts of 2 to 4 scroll events (under `10%` clean single-event frames), with `43.1%` P75 frame-to-frame delta jitter and 50% mid-glide dips; DRM VBlank locking with an `8.5 ms` lookback resampler raised clean single-event delivery from under `10%` to `98.0%`. On `uinput` transports, `SOURCE_WHEEL` hit `libinput`'s `ACC_V120_THRESHOLD = 60` and froze `30/30` diagonal 2D panning frames (`dx != 0`), while `SOURCE_CONTINUOUS` delivered `10 px` (`1:1`) in Zed versus `60` to `90 CSS px` in Firefox. Full tables are in [docs/rationale.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/rationale.md).

[^coarse-res]: For example, the Framework 13's PixArt `PIXA3854` (`093A:0274`) reports `1338 x 877` logical counts over `111.4 x 73.0 mm` (`12 counts/mm`) by default, even though the controller tracks natively at `96 counts/mm` (`10704 x 7016`). By comparison, modern built-in MacBook trackpads report roughly `95` to `99 counts/mm` (for example, `12312` counts over `124.80 mm` on a 14-inch Apple Silicon MacBook Pro).

[^pixart-udev]: PixArt `PIXA3854` (`093A:0274`), used in Framework laptops. Enabling `hidraw` access for the active desktop seat takes a one-line `udev` `TAG+="uaccess"` rule; see [docs/hardware-assist.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/hardware-assist.md#2-enabling-pixart-pixa3854-on-linux-framework-laptops).

[^i2c-polling]: Reading the `PIXA3854`'s 19x29 capacitance heatmap (`1102` bytes over I2C) takes `~42` to `53 ms` (or `~23` to `35 ms` when row-capped below the contact). Continuous polling every `100 ms` dropped the host `evdev` scan rate from `141.8 Hz` to `120.8 Hz` and caused a `341 ms` stall; triggering a single row-capped read only on unverified contact landings avoids bus contention completely ([docs/rationale.md](https://github.com/linuxtouchpad/libtouchpadphysics/blob/main/docs/rationale.md#6-why-put-capacitive-hardware-assists-in-an-optional-companion-library)).
