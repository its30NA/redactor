//! The web view on macOS: built from our own configuration, then hardened.
//!
//! Two things can only be decided before a `WKWebView` exists: where it keeps web data, and
//! whether Writing Tools may read the page. Tauri offers no setting for the second, so the
//! window gets a configuration made here. A view built from a configuration it is handed
//! keeps that configuration's data store (Tauri's `incognito` is then not looked at), so this
//! one names the store that keeps nothing on disk itself.
//!
//! Everything here runs on the main thread: WebKit's classes live there.

use objc2::rc::Retained;
use objc2::runtime::NSObjectProtocol;
use objc2::{msg_send, sel, MainThreadMarker};
use objc2_foundation::NSProcessInfo;
use objc2_web_kit::{WKPreferences, WKWebView, WKWebViewConfiguration, WKWebsiteDataStore};
use tauri::{AppHandle, LogicalPosition, TitleBarStyle, WebviewWindow, WebviewWindowBuilder, Wry};

use crate::platform::WebviewHardening;

/// `NSWritingToolsBehaviorNone`: Writing Tools neither read nor rewrite the page's text.
const WRITING_TOOLS_NONE: isize = -1;

/// The page's title bar (`--titlebar-h` in app/ui/src/styles/tokens.css), in points: the traffic
/// lights' middle goes on its middle. AppKit's own place suits its 28-pt bar, not ours (A2 of the
/// Mac hand test: 6 to 8 pt too high).
const TITLE_BAR_HEIGHT: f64 = 44.0;

/// The close button's left edge, in points from the window's left.
const TRAFFIC_LIGHT_X: f64 = 10.0;

/// The traffic lights as one macOS draws them.
#[derive(Clone, Copy, Debug)]
struct Buttons {
    /// A button's size, in points.
    size: f64,
    /// AppKit's own gap under the buttons in the strip that holds them. tao
    /// (`inset_traffic_lights`) makes the strip button + y high and keeps that gap, so a button's
    /// top lands at y minus it. Measured by the scripted Mac run with y 15: middles at 17 pt
    /// (macOS 15) and 13 pt (macOS 26).
    gap: f64,
}

const MACOS_15: Buttons = Buttons {
    size: 14.0,
    gap: 5.0,
};
const MACOS_26: Buttons = Buttons {
    size: 16.0,
    gap: 10.0,
};

/// The buttons of the macOS whose major version is `major`: macOS 26's from 16 on (an app built
/// with an older SDK is told 16.0 for 26), the earlier ones' (13 to 15) below that.
fn buttons(major: isize) -> Buttons {
    if major >= 16 {
        MACOS_26
    } else {
        MACOS_15
    }
}

/// The position tao is given (`traffic_light_position`): the buttons' middle on the middle of
/// the title bar.
fn traffic_lights(b: Buttons) -> (f64, f64) {
    let top = (TITLE_BAR_HEIGHT - b.size) / 2.0;
    (TRAFFIC_LIGHT_X, top + b.gap)
}

/// The configuration the app's web view is built from: no web data on disk, no Writing
/// Tools, no inline predictions, and the preferences of `harden_preferences`.
pub fn configuration(mtm: MainThreadMarker) -> Retained<WKWebViewConfiguration> {
    // SAFETY: `mtm` proves the main thread. The setters get live objects of the types they
    // name. The two selectors newer than macOS 13 (Writing Tools: 15, inline predictions:
    // 14) are sent only where the configuration answers them, and `setWritingToolsBehavior:`
    // takes an NSInteger.
    unsafe {
        let config = WKWebViewConfiguration::new(mtm);
        config.setWebsiteDataStore(&WKWebsiteDataStore::nonPersistentDataStore(mtm));
        harden_preferences(&config.preferences());
        if config.respondsToSelector(sel!(setWritingToolsBehavior:)) {
            let _: () = msg_send![&*config, setWritingToolsBehavior: WRITING_TOOLS_NONE];
        }
        if config.respondsToSelector(sel!(setAllowsInlinePredictions:)) {
            config.setAllowsInlinePredictions(false);
        }
        config
    }
}

/// Scripts open no windows, no address is sent to a Safe Browsing look-up, and no element
/// goes fullscreen.
fn harden_preferences(preferences: &WKPreferences) {
    // SAFETY: plain setters, all older than macOS 13; `WKPreferences` is main-thread-only,
    // so holding one means this is the main thread.
    unsafe {
        preferences.setJavaScriptCanOpenWindowsAutomatically(false);
        preferences.setFraudulentWebsiteWarningEnabled(false);
        preferences.setElementFullscreenEnabled(false);
    }
}

/// What can be set on the built view: no back and forward swipes, no pinch zoom, no link
/// previews, and the preferences once more (the builder switches element fullscreen on).
pub fn harden_view(view: &WKWebView) {
    // SAFETY: plain setters and getters, all older than macOS 13; `WKWebView` is
    // main-thread-only, so holding one means this is the main thread.
    unsafe {
        view.setAllowsBackForwardNavigationGestures(false);
        view.setAllowsMagnification(false);
        view.setAllowsLinkPreview(false);
        harden_preferences(&view.configuration().preferences());
    }
}

/// The macOS web view: our configuration before it exists, `harden_view` after.
pub struct WkHardening;

impl WebviewHardening for WkHardening {
    /// The window gets the system's own title bar buttons over our title bar, and the web
    /// view our configuration. The window is built in `setup`, on the main thread; anywhere
    /// else the configuration cannot be made and the builder keeps Tauri's own.
    fn prepare<'a>(
        &self,
        builder: WebviewWindowBuilder<'a, Wry, AppHandle>,
    ) -> WebviewWindowBuilder<'a, Wry, AppHandle> {
        let major = NSProcessInfo::processInfo()
            .operatingSystemVersion()
            .majorVersion;
        let (x, y) = traffic_lights(buttons(major));
        let builder = builder
            .decorations(true)
            .title_bar_style(TitleBarStyle::Overlay)
            .hidden_title(true)
            .traffic_light_position(LogicalPosition::new(x, y));
        match MainThreadMarker::new() {
            Some(mtm) => builder.with_webview_configuration(configuration(mtm)),
            None => builder,
        }
    }

    fn harden(&self, window: &WebviewWindow) {
        let _ = window.with_webview(|webview| {
            // SAFETY: Tauri runs this on the main thread and hands over the live
            // `WKWebView`, which it keeps alive for the length of the call.
            let view: &WKWebView = unsafe { &*webview.inner().cast() };
            harden_view(view);
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The free space the page's title bar leaves on its left for the traffic lights
    /// (TitleBar.svelte), in points.
    const TITLE_BAR_FREE_LEFT: f64 = 78.0;

    /// From one button's left edge to the next one's, as the scripted Mac run measured it:
    /// 20 pt for macOS 15's 14-pt buttons, 23 pt for macOS 26's 16-pt ones.
    fn step(b: Buttons) -> f64 {
        if b.size > 14.0 {
            23.0
        } else {
            20.0
        }
    }

    #[test]
    fn the_traffic_lights_sit_in_the_middle_of_the_title_bar() {
        for major in [13, 14, 15, 16, 26, 27] {
            let b = buttons(major);
            let (x, y) = traffic_lights(b);
            // Where the buttons land: their top at y minus AppKit's gap (tao keeps the gap).
            let middle = y - b.gap + b.size / 2.0;
            assert!(
                (middle - TITLE_BAR_HEIGHT / 2.0).abs() <= 0.5,
                "macOS {major}: middle {middle}"
            );
            let right = x + 2.0 * step(b) + b.size;
            assert!(
                right <= TITLE_BAR_FREE_LEFT - 4.0,
                "macOS {major}: the buttons end at {right}, the logo starts at 78"
            );
        }
    }

    /// What the scripted Mac run measured with y 15 is what the gaps say: middles at 17 pt on
    /// macOS 15 and 13 pt on macOS 26.
    #[test]
    fn the_gaps_match_the_measured_run() {
        for (major, measured) in [(15, 17.0), (26, 13.0)] {
            let b = buttons(major);
            assert_eq!(15.0 - b.gap + b.size / 2.0, measured, "macOS {major}");
        }
    }

    #[test]
    fn macos_26_as_an_older_sdk_names_it() {
        assert_eq!(buttons(16).size, 16.0);
        assert_eq!(buttons(15).size, 14.0);
    }
}
