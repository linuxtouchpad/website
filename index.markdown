---
layout: home
---

<div style="background-color: #e2e2e2; text-align: center;">
  <img src="{{ '/assets/images/logo-transparent.png' }}" width="230">
</div>

<p></p>

# Welcome!

If you've ever been frustrated with the touchpad experience on Linux and subsequently felt like taking a deep dive to fix it yourself, you're not alone! This guide exists to help you find kindred engineers, and the quickest possible path to efficacy in a complex software stack.

## [RFC: A shared touchpad physics layer for Wayland]({% link _posts/2027-01-01-rfc-shared-touchpad-physics-wayland.markdown %}) <span class="rfc-tag rfc-tag-date">Jan 1, 2027</span>
{: .heading-with-tag}

Smooth scrolling, inertial momentum, and reliable palm rejection still fall into an ownership gap between `libinput`, Wayland compositors, and UI toolkits. We're proposing a shared touchpad physics library that lives inside the compositor alongside `libinput` (never replacing it), paired with a way for capable touchpads to go beyond lowest-common-denominator `evdev` data.

We built [`libtouchpadphysics`](https://github.com/linuxtouchpad/libtouchpadphysics) in C11 and Rust as a working reference implementation running today in `cosmic-comp`. Before the design settles, we'd love feedback from Wayland compositor, `libinput`, kernel, and toolkit maintainers on whether this is the right shape for the stack.

- **RFC:** [A shared touchpad physics layer for Wayland compositors]({% link _posts/2027-01-01-rfc-shared-touchpad-physics-wayland.markdown %})
- **Try the code:** [libtouchpadphysics](https://github.com/linuxtouchpad/libtouchpadphysics) and the [COSMIC `touchpadphysics` branch](https://github.com/canadaduane/cosmic-comp/tree/touchpadphysics)
- **Join the conversation:** [RFC discussion thread on GitHub](https://github.com/linuxtouchpad/discussion/discussions/14)

## How you can help

- **Bring it to another compositor:** Help prototype `libtouchpadphysics` in `mutter`, `kwin`, `wlroots`, or `niri`, or test the `cosmic-comp` branch on different laptops and display refresh rates.
- **Add hardware support:** Help map raw `hidraw` capacitance data and firmware dead zones for other laptop controllers (Elan, Synaptics, Goodix, etc.) so more hardware can go beyond lowest-common-denominator `evdev`.
- **Tackle another touchpad quirk:** Working on a kernel HID driver, a `libinput` patch, or your own tool? Say hello on the [forum]({{ site.ltp.forum_url }}) or in [Discord chat]({{ site.ltp.discord_url }}), or browse our [Docs]({% link docs.markdown %}) and [Resources]({% link resources.markdown %}).

# Posts
